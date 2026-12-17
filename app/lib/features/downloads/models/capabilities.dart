import 'series_models.dart';

// =============================================================================
// capabilities.dart — the parser contract layer.
//
// Instead of one fat `SeriesCapable` interface that every provider had to
// implement (and mostly stub out), each optional behaviour is its own
// capability. A site parser implements the capabilities it actually supports
// and the Discover page probes them at runtime with Dart `is` checks:
//
//   DownloadParser        (required)  — basic keyword search
//   CatalogCapable        (optional)  — scrape curated catalogues/collections
//   SeriesCapable         (optional)  — browse series/issues/chapters
//   PaginationCapable     (optional)  — walk result pages next/previous
//
// This file is deliberately pure Dart (no Flutter imports) so the whole
// contract layer can be unit-tested with the plain Dart SDK.
//
// DISCLAIMER: the scraping feature of this app is for educational study of
// web-scraping techniques only. See the project README.
// =============================================================================

/// The contract every site parser fulfils. The provider registry
/// (`download/services/provider_registry.dart`) instantiates parsers through
/// this interface, and the UI only ever talks to capabilities.
abstract class DownloadParser {
  /// Stable identifier, e.g. 'libgen' — matches the DownloadProvider enum name.
  String get id;

  /// Human readable name shown on the choice chip, e.g. 'Standard Ebooks'.
  String get displayName;

  /// Plain keyword search for individual downloadable books.
  /// Parsers that also implement [PaginationCapable] remember the last query
  /// so [PaginationCapable.nextPage]/[previousPage] can continue this search.
  Future<List<SeriesModel>> search({required String query});

  /// Release the underlying HTTP resources. Called when the page swaps parsers.
  void dispose() {}
}

/// A collection listed on a provider's catalogue page.
///
/// Examples: "100 Influential Books of the 20th Century" on Standard Ebooks'
/// /collections page, or Project Gutenberg's bookshelves such as
/// "Adventure" or "Children's Book Series".
class CatalogEntry {
  final String id;
  final String title;
  final String url;
  final String? description;

  const CatalogEntry({
    required this.id,
    required this.title,
    required this.url,
    this.description,
  });

  @override
  String toString() => title;
}

/// Capability: the parser can scrape the provider's curated catalogue of
/// book collections (Standard Ebooks collections, Gutenberg bookshelves).
///
/// The Discover page calls [getCatalogue] as soon as the user selects a chip
/// whose parser is `is CatalogCapable`, and shows the entries in a list.
/// Tapping an entry calls [getCatalogBooks] and funnels the result into the
/// shared series download view.
abstract class CatalogCapable {
  /// Scrape the catalogue index — the page that lists the collections
  /// themselves (e.g. https://standardebooks.org/collections).
  ///
  /// [query] optionally narrows the list; parsers may implement this
  /// client-side or server-side, whichever the site offers.
  Future<List<CatalogEntry>> getCatalogue({String? query});

  /// Scrape the books that belong to the collection at [catalogUrl].
  /// Returned as [VolumeInfo] so the existing series download view can be
  /// reused unchanged for catalogue browsing.
  Future<List<VolumeInfo>> getCatalogBooks({required String catalogUrl});
}

/// Capability: the parser can browse *series* — libgen book series and comic
/// series (the `curtab=s` section of libgen), and manga chapter lists.
///
/// Manga keeps its existing flow (search → tap card → chapter list); the
/// "Series" sub-filter on the Discover page is what exposes libgen's series
/// section. Comics appear inside that same section because libgen serves
/// book series and comic series from the same series index.
abstract class SeriesCapable {
  /// Search the provider's series index (not the plain file search).
  Future<List<SeriesModel>> searchSeries({required String query});

  /// Resolve the volumes/issues/chapters of the series at [seriesUrl].
  Future<List<VolumeInfo>> getVolumes({required String seriesUrl});
}

/// Capability: the parser can resolve a result/detail URL into the concrete
/// file URL that a download manager can fetch.
///
/// Some sites hand out detail pages in search results (cheap to scrape) and
/// only expose the real file link after fetching that page. When a result's
/// URL is not directly downloadable, the download flow asks the parser to
/// resolve it first:
///
///  * Standard Ebooks — detail page → `a.epub[property='schema:contentUrl']`
///  * Libgen series   — edition.php page → first file variant's download URL
///
/// Parsers whose search already returns direct file URLs do not implement
/// this capability.
abstract class DownloadUrlResolver {
  /// Turn [resultUrl] (as it appeared in search results or a volume list)
  /// into a downloadable file URL. Returns [resultUrl] unchanged when it
  /// already points at a file.
  Future<String> resolveDownloadUrl(String resultUrl);
}

/// Capability: the provider's result lists are paginated by the remote site.
///
/// Pagination detection is deliberately *parser specific* — every site
/// packages its pager differently:
///
///  * Standard Ebooks renders a `nav.pagination` with `rel="next"` /
///    `rel="prev"` anchors — we follow those links.
///  * Project Gutenberg renders previous/next anchors in its search pager —
///    we match the anchor text/href pattern.
///  * Libgen has no pager markup at all; it paginates purely with a `page=N`
///    URL parameter, so "has another page" is inferred when a result page
///    comes back completely full (rows == requested result size).
///
/// Implementations keep their position (current page + last query) internally,
/// which is why the Discover page holds one parser instance per session
/// instead of creating a fresh one for every request.
abstract class PaginationCapable {
  /// Whether the most recent fetch indicates a following page exists.
  bool get hasNextPage;

  /// Whether a page before the current one exists (current page > 1).
  bool get hasPreviousPage;

  /// The 1-based page number the parser is currently positioned on.
  int get currentPage;

  /// Fetch the next result page. Returns an empty list when none exists.
  Future<List<SeriesModel>> nextPage();

  /// Fetch the previous result page. Returns an empty list when on page 1.
  Future<List<SeriesModel>> previousPage();
}
