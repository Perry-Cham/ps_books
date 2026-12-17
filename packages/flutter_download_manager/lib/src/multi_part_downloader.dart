import 'dart:io';
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;

import 'download_parts_info.dart';
import 'download_status.dart';

/// Handles multi-connection (multi-threaded) downloads with pause/resume support
class MultiPartDownloader {
  final Dio dio;
  final int connections;
  static const String partialExtension = ".partial";
  static const String tempExtension = ".temp";

  MultiPartDownloader({
    required this.dio,
    required this.connections,
  });

  /// Send a HEAD request to get the file size from the server
  Future<int?> getFileSize(String url) async {
    try {
      final response = await dio.head(
        url,
        options: Options(
          followRedirects: true,
          receiveTimeout: const Duration(seconds: 30),
        ),
      );

      // Try Content-Length header first
      final contentLength = response.headers.value('content-length');
      if (contentLength != null) {
        return int.tryParse(contentLength);
      }

      // Some servers return Accept-Ranges but not Content-Length on HEAD
      // We'll need to handle this case in the download method
      return null;
    } catch (e) {
      if (kDebugMode) {
        print('Error getting file size: $e');
      }
      return null;
    }
  }

  /// Check if server supports range requests
  Future<bool> supportsRangeRequests(String url) async {
    try {
      final response = await dio.head(
        url,
        options: Options(
          followRedirects: true,
          receiveTimeout: const Duration(seconds: 30),
        ),
      );

      final acceptRanges = response.headers.value('accept-ranges');
      return acceptRanges?.toLowerCase() == 'bytes';
    } catch (e) {
      if (kDebugMode) {
        print('Error checking range support: $e');
      }
      return false;
    }
  }

  /// Download a file using multiple connections
  ///
  /// [url] - The URL to download from
  /// [savePath] - Where to save the file
  /// [cancelToken] - For canceling the download
  /// [onProgress] - Progress callback (0.0 to 1.0)
  /// Returns true if download completed successfully
  Future<bool> download(
    String url,
    String savePath,
    CancelToken cancelToken, {
    void Function(double progress)? onProgress,
  }) async {
    final partialFilePath = '$savePath$partialExtension';
    final partialFile = File(partialFilePath);

    // Check for existing parts file (resumable download)
    final loadedPartsFile = await DownloadPartsFile.load(partialFilePath);
    final bool resetPartial = loadedPartsFile == null;
    late final DownloadPartsFile partsFile;

    if (loadedPartsFile == null) {
      // New download - get file size and create parts
      final fileSize = await getFileSize(url);

      if (fileSize == null || fileSize <= 0) {
        if (kDebugMode) {
          print('Could not determine file size, falling back to single connection');
        }
        return false; // Signal to use single-connection download
      }

      // Check if server supports range requests
      final supportsRanges = await supportsRangeRequests(url);
      if (!supportsRanges && connections > 1) {
        if (kDebugMode) {
          print('Server does not support range requests, using single connection');
        }
        return false;
      }

      partsFile = DownloadPartsFile.create(
        filePath: partialFilePath,
        savePath: savePath,
        totalConnections: connections,
        totalFileSize: fileSize,
      );
    } else {
      partsFile = loadedPartsFile;
    }

    // The output file must exist at exactly the expected length before any
    // part is written. If it is missing or a different size, the existing
    // parts metadata cannot be trusted (and may be from an old, corrupt
    // download), so discard it and start over.
    var needsReset = resetPartial;
    if (!needsReset) {
      final exists = await partialFile.exists();
      if (!exists || await partialFile.length() != partsFile.totalFileSize) {
        needsReset = true;
      }
    }

    if (needsReset) {
      for (final part in partsFile.parts) {
        part.downloadedBytes = 0;
      }
      await _resetPartialFile(partialFile, partsFile.totalFileSize);
      await partsFile.save();
    } else {
      // Only fully-complete or untouched parts are valid. A partially
      // downloaded part was never written to the output file, so it must be
      // downloaded from its start.
      var partsChanged = false;
      for (final part in partsFile.parts) {
        if (part.downloadedBytes != 0 && !part.isComplete) {
          part.downloadedBytes = 0;
          partsChanged = true;
        } else if (part.downloadedBytes > part.length) {
          part.downloadedBytes = 0;
          partsChanged = true;
        }
      }
      if (partsChanged) {
        await partsFile.save();
      }
    }

    try {
      var failedParts = 0;
      final totalParts = partsFile.parts.length;
      final inFlightBytes = List<int>.filled(totalParts, 0);

      void reportProgress() {
        if (onProgress == null) return;
        var downloaded = 0;
        for (var i = 0; i < totalParts; i++) {
          final part = partsFile.parts[i];
          if (part.isComplete) {
            downloaded += part.length;
          } else {
            var active = inFlightBytes[i];
            final maxActive = part.remainingBytes;
            if (active > maxActive) active = maxActive;
            if (active > 0) downloaded += active;
          }
        }
        final progress = partsFile.totalFileSize <= 0
            ? 0.0
            : (downloaded / partsFile.totalFileSize).clamp(0.0, 1.0);
        onProgress(progress);
      }

      // Serialize commits to the output file and to the parts metadata so two
      // finishing parts can never write/truncate the file or metadata at the
      // same time.
      Future<void> writeQueue = Future<void>.value();
      Future<void> enqueueWrite(Future<void> Function() action) {
        final completer = Completer<void>();
        writeQueue = writeQueue.then((_) async {
          try {
            await action();
            completer.complete();
          } catch (e, st) {
            completer.completeError(e, st);
          }
        });
        return completer.future;
      }

      // Launch download for each part
      final futures = <Future<void>>[];

      for (final part in partsFile.parts) {
        if (part.isComplete) {
          continue;
        }

        futures.add(() async {
          final success = await _downloadPart(
            url: url,
            partialFilePath: partialFilePath,
            part: part,
            cancelToken: cancelToken,
            totalFileSize: partsFile.totalFileSize,
            onPartProgress: (partIndex, bytesDownloaded) {
              if (partIndex >= 0 && partIndex < inFlightBytes.length) {
                inFlightBytes[partIndex] = bytesDownloaded;
              }
              reportProgress();
            },
          );

          if (!success) {
            failedParts++;
            return;
          }

          try {
            await enqueueWrite(() async {
              final tempFile = File(
                  '$partialFilePath.part${part.partIndex}$tempExtension');
              await _commitPart(
                partialFilePath: partialFilePath,
                tempFile: tempFile,
                part: part,
              );
              part.downloadedBytes = part.length;
              inFlightBytes[part.partIndex] = 0;
              await partsFile.save();
              reportProgress();
            });
          } catch (e) {
            if (kDebugMode) {
              print('Error committing part ${part.partIndex}: $e');
            }
            failedParts++;
          }
        }());
      }

      // Wait for all parts to complete
      await Future.wait(futures);
      await writeQueue;

      // Final update to parts file
      await partsFile.save();

      if (failedParts > 0 && !cancelToken.isCancelled) {
        if (kDebugMode) {
          print('$failedParts parts failed to download');
        }
        return false;
      }

      if (cancelToken.isCancelled) {
        return false;
      }

      if (!partsFile.allComplete) {
        return false;
      }

      final actualSize = await partialFile.length();
      if (actualSize != partsFile.totalFileSize) {
        if (kDebugMode) {
          print('Multi-part download size mismatch: expected '
              '${partsFile.totalFileSize}, got $actualSize');
        }
        return false;
      }

      // Rename to final path
      final finalFile = File(savePath);
      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      await partialFile.rename(savePath);

      // Clean up parts file
      await partsFile.delete();

      return true;
    } catch (e) {
      if (kDebugMode) {
        print('Multi-part download error: $e');
      }

      // Save current progress before throwing
      await partsFile.save();
      rethrow;
    }
  }

  /// Create (or truncate) the output file and extend it to [totalFileSize].
  Future<void> _resetPartialFile(File file, int totalFileSize) async {
    if (await file.exists()) {
      await file.delete();
    }
    final raf = await file.open(mode: FileMode.write);
    try {
      if (totalFileSize > 0) {
        await raf.setPosition(totalFileSize - 1);
        await raf.writeByte(0);
      }
    } finally {
      await raf.close();
    }
  }

  /// Write a fully-downloaded part into the output file at its byte offset.
  Future<void> _commitPart({
    required String partialFilePath,
    required File tempFile,
    required DownloadPartInfo part,
  }) async {
    final startOffset = part.currentBytePosition;
    final expectedLength = part.endByte - startOffset + 1;

    if (!await tempFile.exists()) {
      throw StateError('Temp part file missing for part ${part.partIndex}');
    }
    final actualLength = await tempFile.length();
    if (actualLength != expectedLength) {
      throw StateError(
        'Part ${part.partIndex} size mismatch: expected $expectedLength, '
        'got $actualLength',
      );
    }

    // FileMode.append is the only Dart file mode that does not truncate an
    // existing file. setPosition() still positions the next write at the
    // requested offset. Writes are serialized by the caller.
    final raf = await File(partialFilePath).open(mode: FileMode.append);
    try {
      await raf.setPosition(startOffset);
      await for (final chunk in tempFile.openRead()) {
        await raf.writeFrom(chunk);
      }
    } finally {
      await raf.close();
    }

    await tempFile.delete();
  }

  bool _matchesContentRange(
    String? contentRange,
    int expectedStart,
    int expectedEnd,
    int totalFileSize,
  ) {
    if (contentRange == null) return false;
    final match =
        RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+|\*)$').firstMatch(contentRange.trim());
    if (match == null) return false;
    final start = int.tryParse(match.group(1)!);
    final end = int.tryParse(match.group(2)!);
    if (start != expectedStart || end != expectedEnd) return false;
    final total = match.group(3)!;
    return total == '*' || total == '$totalFileSize';
  }

  /// Download a specific part/chunk of the file to its temporary part file.
  Future<bool> _downloadPart({
    required String url,
    required String partialFilePath,
    required DownloadPartInfo part,
    required CancelToken cancelToken,
    required int totalFileSize,
    required void Function(int partIndex, int bytesDownloaded) onPartProgress,
  }) async {
    final startByte = part.currentBytePosition;
    final endByte = part.endByte;

    if (startByte > endByte) {
      return true; // Already complete
    }

    final tempPartPath = '$partialFilePath.part${part.partIndex}$tempExtension';
    final tempFile = File(tempPartPath);

    try {
      // Never append to a stale temp part from an interrupted session.
      if (await tempFile.exists()) {
        await tempFile.delete();
      }

      // Use dio.download with proper options for range requests
      // Disable automatic decompression to avoid issues with partial content
      final response = await dio.download(
        url,
        tempPartPath,
        cancelToken: cancelToken,
        deleteOnError: false,
        options: Options(
          headers: {
            HttpHeaders.rangeHeader: 'bytes=$startByte-$endByte',
            HttpHeaders.acceptEncodingHeader: 'identity', // Disable compression
          },
          responseType: ResponseType.bytes,
          receiveDataWhenStatusError: false,
        ),
        onReceiveProgress: (received, total) {
          onPartProgress(
            part.partIndex,
            (startByte - part.startByte) + received,
          );
        },
      );

      final status = response.statusCode;
      final contentEncoding =
          response.headers.value(HttpHeaders.contentEncodingHeader);
      final isIdentityEncoding = contentEncoding == null ||
          contentEncoding.toLowerCase() == 'identity' ||
          contentEncoding.toLowerCase() == 'none';

      // A 200 response to a range request means the server ignored the range
      // and sent the whole file. That is only valid if this part is the entire
      // file. Otherwise writing it at this part's offset would corrupt output.
      final isWholeFileRange = startByte == 0 &&
          part.startByte == 0 &&
          endByte == totalFileSize - 1;
      final validStatus = status == HttpStatus.partialContent ||
          (status == HttpStatus.ok && isWholeFileRange);

      if (validStatus && isIdentityEncoding) {
        if (status == HttpStatus.partialContent &&
            !_matchesContentRange(
                response.headers.value(HttpHeaders.contentRangeHeader),
                startByte,
                endByte,
                totalFileSize)) {
          if (kDebugMode) {
            print('Part ${part.partIndex} returned invalid Content-Range: '
                '${response.headers.value(HttpHeaders.contentRangeHeader)}');
          }
          if (await tempFile.exists()) await tempFile.delete();
          return false;
        }

        final expectedLength = endByte - startByte + 1;
        final actualLength = await tempFile.length();
        if (actualLength == expectedLength) {
          return true;
        }
        if (kDebugMode) {
          print('Part ${part.partIndex} length mismatch: expected '
              '$expectedLength, got $actualLength');
        }
      } else if (kDebugMode) {
        print('Part ${part.partIndex} invalid response: status=$status '
            'contentEncoding=$contentEncoding');
      }

      if (await tempFile.exists()) await tempFile.delete();
      return false;
    } on DioException catch (e) {
      if (await tempFile.exists()) await tempFile.delete();
      if (e.type == DioExceptionType.cancel) {
        if (kDebugMode) {
          print('Part ${part.partIndex} download canceled');
        }
        rethrow;
      }

      if (kDebugMode) {
        print('Error downloading part ${part.partIndex}: $e');
      }
      return false;
    } catch (e) {
      if (await tempFile.exists()) await tempFile.delete();
      if (kDebugMode) {
        print('Unexpected error downloading part ${part.partIndex}: $e');
      }
      return false;
    }
  }

  /// Pause the download by saving current state
  Future<void> pause(String partialFilePath) async {
    final partsFile = await DownloadPartsFile.load(partialFilePath);
    if (partsFile != null) {
      await partsFile.save();
      if (kDebugMode) {
        print('Download paused. Progress saved: ${partsFile}');
      }
    }
  }

  /// Get current progress from parts file
  Future<double?> getProgress(String partialFilePath) async {
    final partsFile = await DownloadPartsFile.load(partialFilePath);
    return partsFile?.progress;
  }

  /// Get download speed estimate based on progress over time
  /// Returns bytes per second, or null if cannot calculate
  Future<double?> getDownloadSpeed(String partialFilePath) async {
    final partsFile = await DownloadPartsFile.load(partialFilePath);
    if (partsFile == null) return null;

    // This is a simplified speed calculation
    // A real implementation would track time deltas
    // For now, return null to indicate speed tracking should be done elsewhere
    return null;
  }

  /// Clean up all temporary files associated with a download
  /// [filePath] should be the partial file path (including .partial extension)
  static Future<void> cleanup(String filePath) async {
    // Delete the partial file itself
    final partialFile = File(filePath);
    if (await partialFile.exists()) {
      await partialFile.delete();
    }
    
    // Delete the parts info file
    final partsFile = File('$filePath${DownloadPartsFile.extension}');
    if (await partsFile.exists()) {
      await partsFile.delete();
    }

    // Also clean up any .partN.temp files
    final dir = path.dirname(filePath);
    final fileName = path.basename(filePath);
    
    if (await Directory(dir).exists()) {
      final dirEntity = Directory(dir);
      await for (final entity in dirEntity.list()) {
        if (entity is File && entity.path.contains(fileName) && 
            entity.path.contains('.part') && entity.path.contains(tempExtension)) {
          await entity.delete();
        }
      }
    }
  }
}
