import 'package:path_provider/path_provider.dart';
import 'package:ps_books/features/downloads/models/series_models.dart';
import 'package:ps_books/features/downloads/parsers/manga/exported.dart';
import 'package:ps_books/features/downloads/parsers/manga/parsers/base.dart' as manga_models;
import 'package:ps_books/features/downloads/parsers/manga/services/download_service.dart';

/// Orchestrates a manga chapter download through the manga pipeline.
///
/// Manga chapters are not single files: the parser fetches the chapter's
/// page image URLs and this service downloads every image and packs it into
/// a CBZ archive. That is why chapter downloads bypass the generic
/// flutter_download_manager flow — there is no single URL to queue, and the
/// progress model (pages, not bytes) is different.
///
/// Lives in the services layer (not the parser layer) because it needs
/// path_provider for the output directory.
Future<DownloadResult> downloadMangaChapter({
  required MangaDownloader downloader,
  required VolumeInfo chapter,
  void Function(int downloaded, int total)? onProgress,
}) async {
  final booksDir = await getApplicationDocumentsDirectory();
  final mangaChapter = manga_models.ChapterInfo(
    chapterUrl: chapter.chapterUrl,
    label: chapter.label,
    id: chapter.id,
  );

  return await downloadChapter(
    parser: downloader.baseParser,
    outputDir: booksDir.path,
    format: "cbz",
    chapter: mangaChapter,
    onProgress: onProgress,
  );
}
