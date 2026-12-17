import 'package:ps_books/features/downloads/models/capabilities.dart';
import 'package:ps_books/features/downloads/models/series_models.dart';
import './parsers/collections.dart';

/// Standard Ebooks parser (standardebooks.org).
///
/// Capabilities implemented:
///  * [DownloadParser]  — keyword search over /ebooks
///  * [CatalogCapable]  — scrape the /collections catalogue
///  * [PaginationCapable] — follow the site's nav.pagination rel=next/prev
///
/// DISCLAIMER: for educational scraping study only — see the README.
class StandardEbooks extends DownloadParser
    implements CatalogCapable, PaginationCapable, DownloadUrlResolver {
  final StebCollectionsScraper _scraper;

  /// The query the results currently on screen belong to; pagination
  /// continues this query.
  String? _lastQuery;

  /// The last page of books fetched, in fetch order (search / next / prev).
  List<StebBookEntry> _lastPageBooks = [];

  StandardEbooks({StebCollectionsScraper? scraper})
      : _scraper = scraper ?? StebCollectionsScraper();

  @override
  String get id => 'steb';

  @override
  String get displayName => 'Standard Ebooks';

  @override
  Future<List<SeriesModel>> search({required String query}) async {
    _lastQuery = query;
    final books = await _scraper.searchBooks(query: query);
    _lastPageBooks = books;
    return books.map(_toSeriesModel).toList();
  }

  @override
  Future<List<CatalogEntry>> getCatalogue({String? query}) async {
    final collections = await _scraper.getCollections();
    final filtered = (query == null || query.trim().isEmpty)
        ? collections
        : collections
            .where((c) => c.title.toLowerCase().contains(query.toLowerCase()))
            .toList();

    return filtered
        .map((c) => CatalogEntry(id: c.url, title: c.title, url: c.url))
        .toList();
  }

  @override
  Future<List<VolumeInfo>> getCatalogBooks({required String catalogUrl}) =>
      getVolumesFromCollection(catalogUrl);

  /// Fetch the books of a collection and resolve their download links.
  Future<List<VolumeInfo>> getVolumesFromCollection(String collectionUrl) async {
    final books = await _scraper.getCollectionBooks(collectionUrl: collectionUrl);
    final volumes = <VolumeInfo>[];

    for (final book in books) {
      final downloadUrl = await _scraper.getDownloadLink(book.detailUrl);
      volumes.add(VolumeInfo(
        id: book.detailUrl,
        label: book.title,
        chapterUrl: downloadUrl ?? book.detailUrl,
      ));
    }

    return volumes;
  }

  // ── PaginationCapable ────────────────────────────────────────────────────

  @override
  bool get hasNextPage => _scraper.lastSearchPager?.hasNext ?? false;

  @override
  bool get hasPreviousPage => _scraper.lastSearchPager?.hasPrevious ?? false;

  @override
  int get currentPage => _scraper.lastSearchPager?.currentPage ?? 1;

  @override
  Future<List<SeriesModel>> nextPage() async {
    final pager = _scraper.lastSearchPager;
    if (pager == null || !pager.hasNext) return const [];
    final books = await _scraper.fetchPage(url: pager.nextUrl!);
    _lastPageBooks = books;
    return books.map(_toSeriesModel).toList();
  }

  @override
  Future<List<SeriesModel>> previousPage() async {
    final pager = _scraper.lastSearchPager;
    if (pager == null || !pager.hasPrevious) return const [];
    final books = await _scraper.fetchPage(url: pager.prevUrl!);
    _lastPageBooks = books;
    return books.map(_toSeriesModel).toList();
  }

  SeriesModel _toSeriesModel(StebBookEntry book) {
    return SeriesModel(
      id: book.detailUrl,
      title: book.title,
      coverUrl: book.coverUrl,
      detailUrl: book.detailUrl,
      kind: SeriesEntryKind.singleBook,
    );
  }

  /// Detail page → concrete .epub file URL. Keeps search fast (no per-result
  /// fetch) while still giving the download manager a real file to fetch.
  ///
  /// Two hops are needed:
  ///  1. detail page → `a.epub[property='schema:contentUrl']`
  ///  2. `/downloads/...epub` → follow the meta-refresh `download-token`
  ///     interstitial, otherwise the "epub" URL yields an HTML page.
  @override
  Future<String> resolveDownloadUrl(String resultUrl) async {
    var resolved = await _scraper.getDownloadLink(resultUrl) ?? resultUrl;
    if (resolved.contains('/downloads/')) {
      final tokenized = await _scraper.resolveDownloadToken(resolved);
      if (tokenized != null) resolved = tokenized;
    }
    return resolved;
  }

  @override
  void dispose() {
    _scraper.dispose();
  }
}
