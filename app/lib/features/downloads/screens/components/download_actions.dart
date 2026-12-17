import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ps_books/features/downloads/models/series_models.dart';
import 'package:ps_books/features/downloads/parsers/manga/exported.dart';
import 'package:ps_books/features/downloads/services/downloader.dart';
import 'package:ps_books/features/downloads/services/manga_chapter_downloader.dart';
import 'package:ps_books/features/downloads/state/download_progress_state.dart';
import 'package:ps_books/features/downloads/state/download_state.dart';

/// The one place where "download this thing" is turned into an actual
/// download. Every screen funnels through here so provider-specific quirks
/// live in exactly one file:
///
///  * manga volumes        → the CBZ chapter pipeline (images → archive),
///                           not the generic byte downloader
///  * detail-page URLs     → resolved through DownloadUrlResolver first
///  * series/catalogue     → carry a SeriesDownloadContext so the finished
///                           book is filed as a "Series Book"
Future<bool> downloadEntry(
  BuildContext context,
  WidgetRef ref, {
  required String url,
  required String title,
  String? seriesTitle,
  String? coverUrl,
  String? volumeLabel,
  bool isSeriesVolume = false,
}) async {
  try {
    final notifier = ref.read(DownloadStateProvider.notifier);

    // Manga chapters go through their own pipeline (page images → CBZ).
    if (notifier.isManga && isSeriesVolume) {
      final volumes = VolumeInfo(
        id: title,
        label: volumeLabel ?? title,
        chapterUrl: url,
      );
      final result = await downloadMangaChapter(
        downloader: notifier.parser as MangaDownloader,
        chapter: volumes,
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Downloaded ${volumeLabel ?? title}')),
        );
      }
      // Import into the library as a series book (same as other volumes).
      await processDownloadedBook(
        result.outputPath,
        seriesContext: SeriesDownloadContext(
          seriesTitle: seriesTitle ?? title,
          coverUrl: coverUrl,
          volumeLabel: volumeLabel ?? title,
        ),
      );
      return true;
    }

    // Parsers that hand out detail pages resolve the real file URL first.
    final resolvedUrl = await notifier.resolveDownloadUrl(url);

    String fileName;
    try {
      fileName = await getFileName(resolvedUrl);
    } catch (_) {
      fileName = resolvedUrl.split('/').last.split('?').first;
    }

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Download has started')),
      );
    }

    await ref.read(downloadProgressProvider.notifier).startDownload(
          resolvedUrl,
          fileName,
          seriesContext: (seriesTitle != null || isSeriesVolume)
              ? SeriesDownloadContext(
                  seriesTitle: seriesTitle ?? title,
                  coverUrl: coverUrl,
                  volumeLabel: volumeLabel ?? title,
                )
              : null,
        );
    return true;
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Download failed: $e')),
      );
    }
    return false;
  }
}
