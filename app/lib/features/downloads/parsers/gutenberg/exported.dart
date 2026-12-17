import 'package:ps_books/features/downloads/models/capabilities.dart';
import 'package:ps_books/features/downloads/models/series_models.dart';
import './parsers/gutenberg.dart';

/// Project Gutenberg parser (gutenberg.org).
///
/// Capabilities implemented:
///  * [DownloadParser]    — keyword search over /ebooks/search
///  * [CatalogCapable]    — scrape the /ebooks/bookshelf catalogue
///  * [PaginationCapable] — search and bookshelf pages both paginate
///
/// Gutenberg book results already carry a direct `/ebooks/{id}.epub3.images`
/// download URL, so no DownloadUrlResolver is needed.
///
/// DISCLAIMER: for educational scraping study only — see the README.
class Gutenberg extends DownloadParser
    implements CatalogCapable, PaginationCapable {
  final GutenbergScraper _scraper;

  /// Tracks the page number the parser is positioned on. Gutenberg's pager
  /// does not always expose the current page in markup, so the parser keeps
  /// its own counter in sync with what it fetched.
  int _page = 1;

  Gutenberg({GutenbergScraper? scraper}) : _scraper = scraper ?? GutenbergScraper();

  @override
  String get id => 'gutenberg';

  @override
  String get displayName => 'Gutenberg';

  String? _lastQuery;

  @override
  Future<List<SeriesModel>> search({required String query}) async {
    _lastQuery = query;
    final books = await _scraper.searchBooks(query: query, page: 1);
    _page = 1;
    return books.map(_toSeriesModel).toList();
  }

  // ── CatalogCapable ──────────────────────────────────────────────────────

  @override
  Future<List<CatalogEntry>> getCatalogue({String? query}) async {
    final collections = await _scraper.getCollections();
    final filtered = (query == null || query.trim().isEmpty)
        ? collections
        : collections
            .where((c) => c.title.toLowerCase().contains(query.toLowerCase()))
            .toList();

    return filtered
        .map((c) => CatalogEntry(id: c.id, title: c.title, url: c.url))
        .toList();
  }

  @override
  Future<List<VolumeInfo>> getCatalogBooks({required String catalogUrl}) =>
      getVolumesFromCollection(catalogUrl);

  /// Fetch the books of a bookshelf, resolving each book's direct epub URL.
  Future<List<VolumeInfo>> getVolumesFromCollection(String collectionUrl) async {
    final books = await _scraper.getCollectionBooks(collectionUrl: collectionUrl);
    return books.map(_bookToVolume).toList();
  }

  // ── PaginationCapable ───────────────────────────────────────────────────

  @override
  bool get hasNextPage => _scraper.lastListPager?.hasNext ?? false;

  @override
  bool get hasPreviousPage => _page > 1;

  @override
  int get currentPage => _page;

  @override
  Future<List<SeriesModel>> nextPage() async {
    final pager = _scraper.lastListPager;
    if (pager == null || !pager.hasNext) return const [];
    // Follow the site's own "next" link when present; otherwise rebuild the
    // URL from the running query/page counter.
    final books = (pager.nextUrl != null)
        ? await _scraper.fetchPage(url: pager.nextUrl!)
        : await _scraper.searchBooks(query: _lastQuery ?? '', page: _page + 1);
    _page += 1;
    return books.map(_toSeriesModel).toList();
  }

  @override
  Future<List<SeriesModel>> previousPage() async {
    if (_page <= 1) return const [];
    final pager = _scraper.lastListPager;
    final books = (pager != null && pager.prevUrl != null)
        ? await _scraper.fetchPage(url: pager.prevUrl!)
        : await _scraper.searchBooks(query: _lastQuery ?? '', page: _page - 1);
    _page -= 1;
    return books.map(_toSeriesModel).toList();
  }

  VolumeInfo _bookToVolume(GutenbergBook b) => VolumeInfo(
        id: b.id,
        label: b.author != null ? '${b.title} - ${b.author}' : b.title,
        chapterUrl: b.downloadUrl ?? b.detailUrl,
      );

  SeriesModel _toSeriesModel(GutenbergBook b) => SeriesModel(
        id: b.id,
        title: b.author != null ? '${b.title} - ${b.author}' : b.title,
        coverUrl: b.coverUrl,
        detailUrl: b.downloadUrl ?? b.detailUrl,
        kind: SeriesEntryKind.singleBook,
      );

  @override
  void dispose() {
    _scraper.dispose();
  }
}
