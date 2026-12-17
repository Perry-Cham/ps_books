import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_download_manager/flutter_download_manager.dart';
import 'package:path_provider/path_provider.dart';
import 'package:ps_books/features/downloads/services/download_history.dart';
import 'package:ps_books/features/downloads/services/series_registry.dart';
import 'package:ps_books/features/library/services/book_processor.dart';
import 'package:ps_books/core/models/book_data.dart';
import 'package:ps_books/features/library/services/bookToDb.dart';

/// The app-wide download manager. `connections: 4` enables the multi-part
/// downloader whose byte-range metadata the failed-download history crawls.
final downloadManager = DownloadManager(maxConcurrentTasks: 3, connections: 4);

final _db = BookToDb();

/// The one and only failed-download catalog used by the Discover page.
final DownloadHistoryStore downloadHistoryStore = DownloadHistoryStore();

/// Where a download that belongs to a series/catalogue should be filed once
/// it completes. Passed alongside [startDownload] and consumed by
/// [processDownloadedBook].
class SeriesDownloadContext {
  /// The Series row the book is grouped under — the series name, the comic
  /// series title, the manga title, or the catalogue entry title.
  final String seriesTitle;

  /// Cover shown on the series card in the library.
  final String? coverUrl;

  /// What this volume/issue/chapter/book is called inside the series.
  final String volumeLabel;

  const SeriesDownloadContext({
    required this.seriesTitle,
    this.coverUrl,
    required this.volumeLabel,
  });
}

/// Ask the download manager for a file name (content-disposition first, URL
/// slug as fallback).
Future<String> getFileName(String url) async {
  final dio = Dio();
  final response = await dio.head(url);

  final contentDisposition = response.headers.value('content-disposition');

  if (contentDisposition != null && contentDisposition.contains('filename=')) {
    final regExp = RegExp(r'filename="?([^";]+)"?');
    final match = regExp.firstMatch(contentDisposition);
    if (match != null) {
      return match.group(1)!;
    }
  }

  return url.split('/').last.split('?').first;
}

/// Post-process a completed download: extract metadata + cover, insert the
/// book into the library. When [seriesContext] is present (downloads from a
/// series or a catalogue) the book is additionally filed under a Series row
/// so the library shows one tidy "series book" instead of hundreds of loose
/// entries.
Future<int?> processDownloadedBook(
  String savePath, {
  SeriesDownloadContext? seriesContext,
}) async {
  final file = File(savePath);
  if (!(await file.exists())) return null;

  final filename = savePath.split('/').last;
  final supportDir = await getApplicationSupportDirectory();
  final coversDir = Directory("${supportDir.path}/Covers");
  await coversDir.create(recursive: true);

  final String extension = filename.split('.').last.toLowerCase();
  int? bookId;

  if ([
    'pdf',
    'epub',
    'fb2',
    'cbz',
    'cbt',
    'cbw',
    'mobi',
    'azw3',
  ].contains(extension)) {
    final fileBytes = await file.readAsBytes();
    final bookData = await processBook(
      fileBytes: fileBytes,
      fileName: filename,
      extension: extension,
      coversDir: coversDir,
    );

    int? seriesId;
    if (seriesContext != null) {
      seriesId = await registerSeriesBook(
        seriesTitle: seriesContext.seriesTitle,
        coverUrl: seriesContext.coverUrl,
      );
    }

    bookId = await _db.addBook(
      name: seriesContext?.volumeLabel ?? bookData.title,
      author: bookData.author,
      extension: extension,
      path: savePath,
      page: (extension == 'pdf' ||
              extension == 'cbz' ||
              extension == 'cbt' ||
              extension == 'cbw')
          ? 1
          : null,
      coverPath: bookData.coverPath,
      series: seriesId,
      isSeries: seriesId != null,
      dateAdded: DateTime.now(),
    );
  } else {
    int? seriesId;
    if (seriesContext != null) {
      seriesId = await registerSeriesBook(
        seriesTitle: seriesContext.seriesTitle,
        coverUrl: seriesContext.coverUrl,
      );
    }

    bookId = await _db.addBook(
      name: seriesContext?.volumeLabel ?? filename.split('.')[0],
      extension: extension,
      path: savePath,
      series: seriesId,
      isSeries: seriesId != null,
      dateAdded: DateTime.now(),
    );
  }

  return bookId;
}
