import 'package:ps_books/features/downloads/models/capabilities.dart';
import 'package:ps_books/features/downloads/models/series_models.dart';
import 'package:ps_books/features/downloads/parsers/gutenberg/exported.dart' as gutenberg;
import 'package:ps_books/features/downloads/parsers/libgen/exported.dart' as libgen;
import 'package:ps_books/features/downloads/parsers/manga/exported.dart' as manga;
import 'package:ps_books/features/downloads/parsers/standard_ebooks/exported.dart' as steb;

/// Which source the Discover page is browsing. Kept as an enum (instead of
/// free strings) so chips and the registry stay in sync at compile time.
enum DownloadProvider { libgen, steb, manga, gutenberg }

/// Which result space a provider is browsing — surfaced as a sub-filter bar
/// on the Discover page, capability driven:
///
///  * libgen     → [books, series]   (SeriesCapable, plus plain search)
///  * steb       → [catalogue, books] (CatalogCapable, plus plain search)
///  * gutenberg  → [catalogue, books] (CatalogCapable, plus plain search)
///  * manga      → [books]            (no bar rendered; flow unchanged)
enum SearchSubMode { books, series, catalogue }

/// Creates and owns the parser instances used by the Discover page.
///
/// One parser instance is kept per (provider, sub-mode) session because the
/// `PaginationCapable` implementations hold their position (current page +
/// last query) in instance state; recreating a parser for every request
/// would reset pagination to page 1.
class ParserRegistry {
  ParserRegistry._();

  /// Instantiates a fresh parser for [provider].
  static DownloadParser create(DownloadProvider provider) {
    switch (provider) {
      case DownloadProvider.libgen:
        return libgen.Libgen();
      case DownloadProvider.steb:
        return steb.StandardEbooks();
      case DownloadProvider.manga:
        return manga.MangaDownloader();
      case DownloadProvider.gutenberg:
        return gutenberg.Gutenberg();
    }
  }

  /// Capability probes used by the UI. Plain `is` checks — no registration
  /// ceremony needed beyond implementing the interface.

  /// Probed once per provider and cached, so widgets can ask "does this
  /// chip have a catalogue?" without instantiating a parser on every build.
  static final Map<DownloadProvider, bool> _catalogCache = {};
  static final Map<DownloadProvider, bool> _seriesCache = {};
  static final Map<DownloadProvider, bool> _paginationCache = {};

  static bool isCatalogCapableProvider(DownloadProvider provider) =>
      _catalogCache.putIfAbsent(provider, () {
        final parser = create(provider);
        final capable = parser is CatalogCapable;
        parser.dispose();
        return capable;
      });

  static bool isSeriesCapableProvider(DownloadProvider provider) =>
      _seriesCache.putIfAbsent(provider, () {
        final parser = create(provider);
        final capable = parser is SeriesCapable;
        parser.dispose();
        return capable;
      });

  static bool isPaginationCapableProvider(DownloadProvider provider) =>
      _paginationCache.putIfAbsent(provider, () {
        final parser = create(provider);
        final capable = parser is PaginationCapable;
        parser.dispose();
        return capable;
      });

  static bool isCatalogCapable(DownloadParser parser) =>
      parser is CatalogCapable;

  static bool isSeriesCapable(DownloadParser parser) =>
      parser is SeriesCapable;

  static bool isPaginationCapable(DownloadParser parser) =>
      parser is PaginationCapable;

  /// The sub-filter modes the page should render for [parser], in display
  /// order. Manga returns a single mode so the bar is hidden entirely.
  static List<SearchSubMode> supportedSubModes(DownloadParser parser) {
    if (parser is CatalogCapable) {
      return [SearchSubMode.catalogue, SearchSubMode.books];
    }
    if (parser is SeriesCapable && parser.id != 'manga') {
      return [SearchSubMode.books, SearchSubMode.series];
    }
    return [SearchSubMode.books];
  }

  /// The sub-mode a provider starts in. Catalogue-capable providers open on
  /// their catalogue (the page calls getCatalogue when the chip is clicked);
  /// everything else starts with a plain keyword search.
  static SearchSubMode defaultSubMode(DownloadParser parser) =>
      parser is CatalogCapable
          ? SearchSubMode.catalogue
          : SearchSubMode.books;
}

/// Run a search against [provider], convenience wrapper for call sites that
/// do not keep a parser instance (tests, one-off searches).
Future<List<SeriesModel>> searchOnce(
  DownloadProvider provider,
  String query, {
  SearchSubMode subMode = SearchSubMode.books,
}) async {
  final parser = ParserRegistry.create(provider);
  SeriesCapable? seriesParser;
  if (parser is SeriesCapable) seriesParser = parser as SeriesCapable;
  try {
    if (subMode == SearchSubMode.series && seriesParser != null) {
      return await seriesParser.searchSeries(query: query);
    }
    return await parser.search(query: query);
  } finally {
    parser.dispose();
  }
}
