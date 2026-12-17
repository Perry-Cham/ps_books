import 'package:ps_books/features/downloads/models/capabilities.dart';
import 'package:ps_books/features/downloads/models/series_models.dart';
import './parsers/series.dart';
import './parsers/files.dart';

/// Which section of libgen a search targets. The Discover page exposes this
/// as a sub-filter when the selected parser implements [SeriesCapable].
enum SearchMode { files, series }

/// Library Genesis parser (libgen.li + mirrors).
///
/// Capabilities implemented:
///  * [DownloadParser]      — keyword search over the files section
///  * [SeriesCapable]       — book series AND comic series (libgen serves
///                            both from the same `curtab=s` series index;
///                            comics are simply series whose issues have
///                            cbz/cbr extensions)
///  * [PaginationCapable]   — `page=N` parameter; "has next" is inferred
///                            from full result pages (no pager markup)
///  * [DownloadUrlResolver] — edition pages → concrete file URLs
///
/// DISCLAIMER: for educational scraping study only — see the README.
class Libgen extends DownloadParser
    implements SeriesCapable, PaginationCapable, DownloadUrlResolver {
  SearchMode mode = SearchMode.files;

  /// Sub-mode the pagination walker is currently on — remembered separately
  /// from [mode] so next/previous stay on the section the user was browsing.
  SearchMode? _paginationMode;
  int _page = 1;
  String? _lastQuery;

  final LibGenScraper _seriesScraper = LibGenScraper();

  Libgen({SearchMode? mode}) : mode = mode ?? SearchMode.files;

  @override
  String get id => 'libgen';

  @override
  String get displayName => 'Libgen';

  @override
  Future<List<SeriesModel>> search({required String query}) async {
    _lastQuery = query;
    _page = 1;
    _paginationMode = SearchMode.files;

    final result = await LibgenFilesScraper.searchPage(query);
    _lastFilesPage = result;
    return result?.books
            .map((b) => SeriesModel(
                  id: b.href,
                  title: b.title,
                  coverUrl: b.image,
                  detailUrl: b.href,
                  kind: SeriesEntryKind.singleBook,
                ))
            .toList() ??
        const [];
  }

  @override
  Future<List<SeriesModel>> searchSeries({required String query}) async {
    _lastQuery = query;
    _page = 1;
    _paginationMode = SearchMode.series;

    final results = await _seriesScraper.searchBooks(query: query);
    return results
        .map((r) => SeriesModel(
              id: r.detailUrl,
              title: r.title,
              coverUrl: r.coverImageUrl,
              detailUrl: r.detailUrl,
              kind: SeriesEntryKind.series,
            ))
        .toList();
  }

  /// Alias so the old `series:` flag call style keeps working.
  Future<List<SeriesModel>> searchWithMode({
    required String query,
    required SearchMode searchMode,
  }) =>
      searchMode == SearchMode.series
          ? searchSeries(query: query)
          : search(query: query);

  @override
  Future<List<VolumeInfo>> getVolumes({required String seriesUrl}) async {
    final issues = await _seriesScraper.getIssueList(detailUrl: seriesUrl);
    return issues.map((i) {
      // Label fallback chain: real title → issue number → edition id. Some
      // mirrors (libgen.la comics list view) ship rows without titles.
      final label = (i.title != null && i.title!.trim().isNotEmpty)
          ? i.title!.trim()
          : (i.issueNumber != null && i.issueNumber!.trim().isNotEmpty)
              ? 'Issue #${i.issueNumber!.trim()}'
              : 'Edition #${i.editionId}';
      return VolumeInfo(
        id: i.editionId,
        label: label,
        chapterUrl: i.editionUrl,
      );
    }).toList();
  }

  /// Resolve edition.php / ads.php links into direct file URLs.
  @override
  Future<String> resolveDownloadUrl(String resultUrl) async {
    if (resultUrl.contains('edition.php')) {
      final resolved = await LibgenFilesScraper.resolveEditionLink(resultUrl);
      return resolved ?? resultUrl;
    }
    if (resultUrl.contains('ads.php')) {
      final resolved = await LibgenFilesScraper.resolveAdsLink(
          resultUrl.replaceFirst(RegExp(r'^https?://[^/]+'), ''));
      return resolved ?? resultUrl;
    }
    return resultUrl;
  }

  // ── PaginationCapable ────────────────────────────────────────────────────

  /// Whether the last fetch was on the series section. Libgen paginates both
  /// sections with the same `page=` parameter, but they are separate result
  /// spaces — the walker never mixes them.
  bool get _walkingSeries => _paginationMode == SearchMode.series;

  /// Files section: the last page object returned by the scraper.
  LibgenSearchPage? _lastFilesPage;

  @override
  bool get hasNextPage {
    if (_lastQuery == null) return false;
    return _walkingSeries
        ? _seriesScraper.likelyHasNextPage
        : (_lastFilesPage?.likelyHasNextPage ?? false);
  }

  @override
  bool get hasPreviousPage => _page > 1;

  @override
  int get currentPage => _page;

  @override
  Future<List<SeriesModel>> nextPage() async {
    if (_lastQuery == null) return const [];
    _page += 1;
    try {
      return _walkingSeries
          ? await _searchSeriesPage(_page)
          : await _searchFilesPage(_page);
    } catch (_) {
      _page -= 1;
      rethrow;
    }
  }

  @override
  Future<List<SeriesModel>> previousPage() async {
    if (_page <= 1) return const [];
    _page -= 1;
    try {
      return _walkingSeries
          ? await _searchSeriesPage(_page)
          : await _searchFilesPage(_page);
    } catch (_) {
      _page += 1;
      rethrow;
    }
  }

  Future<List<SeriesModel>> _searchSeriesPage(int page) async {
    final results =
        await _seriesScraper.searchBooks(query: _lastQuery!, page: page);
    return results
        .map((r) => SeriesModel(
              id: r.detailUrl,
              title: r.title,
              coverUrl: r.coverImageUrl,
              detailUrl: r.detailUrl,
              kind: SeriesEntryKind.series,
            ))
        .toList();
  }

  Future<List<SeriesModel>> _searchFilesPage(int page) async {
    final result = await LibgenFilesScraper.searchPage(_lastQuery!, page: page);
    _lastFilesPage = result;
    return result?.books
            .map((b) => SeriesModel(
                  id: b.href,
                  title: b.title,
                  coverUrl: b.image,
                  detailUrl: b.href,
                  kind: SeriesEntryKind.singleBook,
                ))
            .toList() ??
        const [];
  }

  @override
  void dispose() {
    _seriesScraper.dispose();
  }
}
