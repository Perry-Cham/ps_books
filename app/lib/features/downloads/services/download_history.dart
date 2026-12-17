import 'dart:convert';
import 'dart:io';

// =============================================================================
// download_history.dart — the failed-download catalog.
//
// Background: `flutter_download_manager` keeps failed tasks in memory but the
// app used to delete them from its own state seconds later, so a failed
// download was simply *gone* — no way to see it, and no way to restart it
// (re-adding the same URL silently no-oped against the stale task).
//
// This store fixes that with an on-disk catalog of every failed download:
//
//   * the download URL and the file name we asked for,
//   * how many bytes made it to disk (the `.partial` file length),
//   * the byte-range parts metadata that the multi-part downloader already
//     maintains on disk (`<file>.partial.download.parts`) — crawled and
//     copied into the record so the history menu can show exactly which
//     byte ranges of which part are missing,
//   * the error message.
//
// The downloader "crawls" this catalog for the Download History menu; Retry
// re-queues the download and `flutter_download_manager` resumes from the
// partial file / parts metadata that is still on disk.
//
// This file is pure Dart (no Flutter imports) with an injectable base
// directory, so it runs and is tested with the plain Dart SDK.
// =============================================================================

/// Byte-range metadata for one part of a multi-part download.
class DownloadPartMeta {
  final int partIndex;
  final int startByte;
  final int endByte;
  final int downloadedBytes;

  const DownloadPartMeta({
    required this.partIndex,
    required this.startByte,
    required this.endByte,
    required this.downloadedBytes,
  });

  int get remainingBytes => (endByte - startByte + 1) - downloadedBytes;
  bool get isComplete => downloadedBytes >= (endByte - startByte + 1);

  Map<String, dynamic> toJson() => {
        'partIndex': partIndex,
        'startByte': startByte,
        'endByte': endByte,
        'downloadedBytes': downloadedBytes,
      };

  factory DownloadPartMeta.fromJson(Map<String, dynamic> json) =>
      DownloadPartMeta(
        partIndex: json['partIndex'] as int,
        startByte: json['startByte'] as int,
        endByte: json['endByte'] as int,
        downloadedBytes: json['downloadedBytes'] as int? ?? 0,
      );
}

/// One entry in the failed-download history.
class FailedDownloadRecord {
  final String url;
  final String fileName;
  final String? savePath;
  final DateTime attemptedAt;
  final String? error;

  /// Bytes that reached disk before the failure (from the `.partial` file).
  final int? bytesDownloaded;

  /// Total file size when the server advertised it / parts metadata exists.
  final int? totalFileSize;

  /// Byte-range parts from the multi-part downloader, when it was used.
  final List<DownloadPartMeta>? parts;

  const FailedDownloadRecord({
    required this.url,
    required this.fileName,
    this.savePath,
    required this.attemptedAt,
    this.error,
    this.bytesDownloaded,
    this.totalFileSize,
    this.parts,
  });

  /// Overall progress 0.0–1.0 when parts/size metadata is available.
  double? get progress {
    if (totalFileSize == null || totalFileSize! <= 0) return null;
    return (bytesDownloaded ?? 0) / totalFileSize!;
  }

  Map<String, dynamic> toJson() => {
        'url': url,
        'fileName': fileName,
        'savePath': savePath,
        'attemptedAt': attemptedAt.toIso8601String(),
        'error': error,
        'bytesDownloaded': bytesDownloaded,
        'totalFileSize': totalFileSize,
        'parts': parts?.map((p) => p.toJson()).toList(),
      };

  factory FailedDownloadRecord.fromJson(Map<String, dynamic> json) =>
      FailedDownloadRecord(
        url: json['url'] as String,
        fileName: json['fileName'] as String,
        savePath: json['savePath'] as String?,
        attemptedAt:
            DateTime.tryParse(json['attemptedAt'] as String? ?? '') ??
                DateTime.now(),
        error: json['error'] as String?,
        bytesDownloaded: json['bytesDownloaded'] as int?,
        totalFileSize: json['totalFileSize'] as int?,
        parts: (json['parts'] as List<dynamic>?)
            ?.map((p) =>
                DownloadPartMeta.fromJson(p as Map<String, dynamic>))
            .toList(),
      );

  FailedDownloadRecord copyWith({
    DateTime? attemptedAt,
    String? error,
    int? bytesDownloaded,
    int? totalFileSize,
    List<DownloadPartMeta>? parts,
  }) =>
      FailedDownloadRecord(
        url: url,
        fileName: fileName,
        savePath: savePath,
        attemptedAt: attemptedAt ?? this.attemptedAt,
        error: error ?? this.error,
        bytesDownloaded: bytesDownloaded ?? this.bytesDownloaded,
        totalFileSize: totalFileSize ?? this.totalFileSize,
        parts: parts ?? this.parts,
      );
}

/// Immutable snapshot of everything the downloader knows about a failure,
/// crawled from disk. See [crawlFailureEvidence].
class FailureEvidence {
  final String url;
  final String fileName;
  final String? savePath;
  final String? error;
  final int? bytesDownloaded;
  final int? totalFileSize;
  final List<DownloadPartMeta>? parts;

  const FailureEvidence({
    required this.url,
    required this.fileName,
    this.savePath,
    this.error,
    this.bytesDownloaded,
    this.totalFileSize,
    this.parts,
  });
}

/// Crawl the disk for what `flutter_download_manager` left behind after a
/// failed download:
///
///  * `<savePath>.partial` — the byte-accurate prefix for single-connection
///    downloads; its length is the resume offset.
///  * `<savePath>.partial.download.parts` — JSON byte-range metadata
///    (start/end/progress per part) written by the multi-part downloader.
///
/// Both are copied into a [FailureEvidence] so the history survives even if
/// the user later clears partials.
FailureEvidence crawlFailureEvidence({
  required String url,
  required String fileName,
  String? savePath,
  String? error,
}) {
  int? bytesDownloaded;
  int? totalFileSize;
  List<DownloadPartMeta>? parts;

  if (savePath != null) {
    try {
      final partial = File('$savePath.partial');
      if (partial.existsSync()) {
        bytesDownloaded = partial.lengthSync();
      }

      final partsFile = File('$savePath.partial.download.parts');
      if (partsFile.existsSync()) {
        final data =
            jsonDecode(partsFile.readAsStringSync()) as Map<String, dynamic>;
        totalFileSize = data['totalFileSize'] as int?;
        parts = (data['parts'] as List<dynamic>?)
            ?.map((p) =>
                DownloadPartMeta.fromJson(p as Map<String, dynamic>))
            .toList();
        // Multi-part progress: sum the per-part byte counters.
        if (parts != null && parts.isNotEmpty) {
          final summed =
              parts.fold<int>(0, (sum, p) => sum + p.downloadedBytes);
          bytesDownloaded = bytesDownloaded == null
              ? summed
              : (summed > bytesDownloaded ? summed : bytesDownloaded);
        }
      }
    } catch (_) {
      // Corrupted metadata must never break history recording.
    }
  }

  return FailureEvidence(
    url: url,
    fileName: fileName,
    savePath: savePath,
    error: error,
    bytesDownloaded: bytesDownloaded,
    totalFileSize: totalFileSize,
    parts: parts,
  );
}

/// The persistent failed-download catalog.
class DownloadHistoryStore {
  final Directory baseDir;

  /// Serialises read-modify-write cycles across all stores sharing a file.
  static final Map<String, Future<void>> _pending = {};

  DownloadHistoryStore({Directory? baseDir})
      : baseDir = baseDir ??
            Directory(
                '${Platform.environment['HOME'] ?? '.'}/.ps_books_downloads');

  File get _file => File('${baseDir.path}/download_history.json');

  Future<List<FailedDownloadRecord>> _read() async {
    try {
      if (!await _file.exists()) return [];
      final content = await _file.readAsString();
      if (content.trim().isEmpty) return [];
      final data = jsonDecode(content) as List<dynamic>;
      return data
          .map((e) =>
              FailedDownloadRecord.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return []; // corrupted history → start clean rather than crash
    }
  }

  Future<void> _write(List<FailedDownloadRecord> records) async {
    await baseDir.create(recursive: true);
    final encoded = const JsonEncoder.withIndent('  ')
        .convert(records.map((r) => r.toJson()).toList());
    await _file.writeAsString(encoded);
  }

  /// Tiny promise-chain mutex so concurrent record/remove calls cannot
  /// interleave read-modify-write cycles (no external dependency).
  Future<T> synchronized<T>(Future<T> Function() action) {
    final previous = _pending.putIfAbsent(_file.path, () => Future.value());
    final result = previous.then((_) => action());
    _pending[_file.path] = result.then((_) {}, onError: (_) {});
    return result;
  }

  /// Record (or refresh) a failure keyed by URL.
  Future<void> recordFailure(FailureEvidence evidence) async {
    // Serialise read-modify-write cycles.
    return synchronized(() async {
      final records = await _read()
        ..removeWhere((r) => r.url == evidence.url);
      records.insert(0, FailedDownloadRecord(
        url: evidence.url,
        fileName: evidence.fileName,
        savePath: evidence.savePath,
        attemptedAt: DateTime.now(),
        error: evidence.error,
        bytesDownloaded: evidence.bytesDownloaded,
        totalFileSize: evidence.totalFileSize,
        parts: evidence.parts,
      ));
      // Cap the catalog so it can never grow unbounded.
      if (records.length > 200) {
        records.removeRange(200, records.length);
      }
      await _write(records);
    });
  }

  /// A download succeeded (possibly after retries) — drop its record.
  Future<void> recordSuccess(String url) => synchronized(() async {
        final records = await _read()..removeWhere((r) => r.url == url);
        await _write(records);
      });

  /// Everything the history menu renders, newest first.
  Future<List<FailedDownloadRecord>> failedDownloads() => synchronized(() async {
        final records = await _read();
        records.sort((a, b) => b.attemptedAt.compareTo(a.attemptedAt));
        return records;
      });

  /// Manual removal (user dismissed a failed entry).
  Future<void> remove(String url) => synchronized(() async {
        final records = await _read()..removeWhere((r) => r.url == url);
        await _write(records);
      });

  /// Drop everything.
  Future<void> clear() => synchronized(() async {
        await _write([]);
      });
}
