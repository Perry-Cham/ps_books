import 'package:ps_books/features/downloads/models/capabilities.dart';
import 'package:ps_books/features/downloads/models/series_models.dart';
import './parsers/weebcentral.dart';
import './parsers/base.dart' as manga_models;

/// Manga parser (WeebCentral).
///
/// Capabilities implemented:
///  * [DownloadParser]  — keyword search
///  * [SeriesCapable]   — volumes == chapters (the search results ARE the
///                        series list; there is no separate series sub-filter)
///
/// Manga does NOT implement [CatalogCapable] (no curated catalogue) or
/// [PaginationCapable] (WeebCentral's simple search returns a single result
/// page). Downloads do not go through the generic file downloader at all:
/// a chapter is a set of page images that get packed into a CBZ — see
/// `download/services/manga_chapter_downloader.dart`.
///
/// DISCLAIMER: for educational scraping study only — see the README.
class MangaDownloader extends DownloadParser implements SeriesCapable {
  WeebCentralParser parser = WeebCentralParser();

  @override
  String get id => 'manga';

  @override
  String get displayName => 'Manga';

  @override
  Future<List<SeriesModel>> search({required String query}) async {
    final results = await parser.search(query);
    return results.map((comic) => SeriesModel(
      id: comic.id,
      title: comic.title,
      coverUrl: comic.coverUrl,
      detailUrl: comic.detailUrl,
      kind: SeriesEntryKind.series,
    )).toList();
  }

  /// For manga, the search results already are the series index, so the
  /// SeriesCapable contract maps straight onto [search].
  @override
  Future<List<SeriesModel>> searchSeries({required String query}) =>
      search(query: query);

  @override
  Future<List<VolumeInfo>> getVolumes({required String seriesUrl}) async {
    final res = await parser.getChapters(detailUrl: seriesUrl);
    return res
        .map((comic) => VolumeInfo(
          id: comic.id,
          label: comic.label,
          chapterUrl: comic.chapterUrl,
        ))
        .toList();
  }

  /// Exposed for the chapter download service (kept out of the parser layer
  /// so this file stays pure Dart).
  manga_models.BaseParser get baseParser => parser;

  @override
  void dispose() {
    // WeebCentralParser is stateless (package:http per-call); nothing to close.
  }
}
