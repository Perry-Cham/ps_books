import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ps_books/features/downloads/models/capabilities.dart';
import 'package:ps_books/features/downloads/models/series_models.dart';
import 'package:ps_books/features/downloads/services/provider_registry.dart';

/// Everything the Discover page renders. All capability-driven decisions
/// (which sub-filters exist, whether the pagination bar appears, whether a
/// chip click immediately loads a catalogue) are resolved here so the
/// widgets stay dumb.
class DownloadState {
  final DownloadProvider downloadProvider;

  /// Which result space of the provider we're browsing (books / series /
  /// catalogue). Providers expose a *subset* via
  /// `ParserRegistry.supportedSubModes`; when only one mode is supported no
  /// sub-filter bar is rendered (manga).
  final SearchSubMode subMode;

  final List<SeriesModel>? searchResults;
  final List<CatalogEntry>? catalogueEntries;

  final bool? loading;
  final String? error;

  // ── pagination (PaginationCapable) ──
  final bool canPaginate;
  final int currentPage;
  final bool hasNextPage;
  final bool hasPreviousPage;

  const DownloadState({
    this.downloadProvider = DownloadProvider.libgen,
    this.subMode = SearchSubMode.books,
    this.searchResults = const [],
    this.catalogueEntries,
    this.loading,
    this.error,
    this.canPaginate = false,
    this.currentPage = 1,
    this.hasNextPage = false,
    this.hasPreviousPage = false,
  });

  DownloadState updateState({
    DownloadProvider? downloadProvider,
    SearchSubMode? subMode,
    List<SeriesModel>? books,
    List<CatalogEntry>? catalogue,
    bool? loading,
    String? error,
    bool clearError = false,
    bool? canPaginate,
    int? currentPage,
    bool? hasNextPage,
    bool? hasPreviousPage,
  }) {
    return DownloadState(
      downloadProvider: downloadProvider ?? this.downloadProvider,
      subMode: subMode ?? this.subMode,
      searchResults: books ?? searchResults,
      catalogueEntries: catalogue ?? catalogueEntries,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
      canPaginate: canPaginate ?? this.canPaginate,
      currentPage: currentPage ?? this.currentPage,
      hasNextPage: hasNextPage ?? this.hasNextPage,
      hasPreviousPage: hasPreviousPage ?? this.hasPreviousPage,
    );
  }
}

class DownloadNotifier extends Notifier<DownloadState> {
  /// The parser instance for the current (provider, sub-mode) session.
  /// Held here — not created per request — because PaginationCapable
  /// implementations keep their position (page + query) in instance state.
  DownloadParser? _parser;

  DownloadParser get parser => _parser!;

  @override
  DownloadState build() {
    ref.onDispose(() {
      _parser?.dispose();
      _parser = null;
    });
    final initial = ParserRegistry.create(DownloadProvider.libgen);
    _parser = initial;
    return DownloadState(
      subMode: ParserRegistry.defaultSubMode(initial),
      canPaginate: ParserRegistry.isPaginationCapable(initial),
    );
  }

  /// Expose the state's copyWith on the notifier (handy for tests and for
  /// callers that want to tweak presentation-only flags like pagination
  /// badges).
  void updateState({
    bool? canPaginate,
    int? currentPage,
    bool? hasNextPage,
    bool? hasPreviousPage,
  }) {
    state = state.updateState(
      canPaginate: canPaginate,
      currentPage: currentPage,
      hasNextPage: hasNextPage,
      hasPreviousPage: hasPreviousPage,
    );
  }

  /// Switch provider chip. Catalogue-capable providers immediately scrape
  /// their catalogue so the user sees the collection list without typing a
  /// search first.
  Future<void> selectProvider(DownloadProvider provider) async {
    if (provider == state.downloadProvider) return;

    _parser?.dispose();
    _parser = ParserRegistry.create(provider);

    state = state.updateState(
      downloadProvider: provider,
      subMode: ParserRegistry.defaultSubMode(_parser!),
      books: const [],
      catalogue: const [],
      loading: false,
      clearError: true,
      canPaginate: ParserRegistry.isPaginationCapable(_parser!),
      currentPage: 1,
      hasNextPage: false,
      hasPreviousPage: false,
    );

    if (_parser is CatalogCapable) {
      await loadCatalogue();
    }
  }

  /// Switch the sub-filter (books / series / catalogue). Pagination position
  /// resets because each sub-mode is its own result space.
  Future<void> selectSubMode(SearchSubMode subMode) async {
    if (subMode == state.subMode) return;

    // Files vs series vs catalogue are separate result spaces; a fresh
    // parser instance guarantees the pagination walker starts at page 1.
    _parser?.dispose();
    _parser = ParserRegistry.create(state.downloadProvider);

    state = state.updateState(
      subMode: subMode,
      books: const [],
      catalogue: subMode == SearchSubMode.catalogue ? const [] : state.catalogueEntries,
      loading: false,
      clearError: true,
      currentPage: 1,
      hasNextPage: false,
      hasPreviousPage: false,
    );

    if (subMode == SearchSubMode.catalogue && _parser is CatalogCapable) {
      await loadCatalogue();
    }
  }

  /// Keyword search. In series sub-mode this hits the SeriesCapable.series
  /// search (libgen's series index); otherwise the plain book search.
  Future<void> search(String query) async {
    if (query.trim().isEmpty) return;

    state = state.updateState(loading: true, clearError: true);
    try {
      if (state.subMode == SearchSubMode.series && _parser is SeriesCapable) {
        final results = await (_parser as SeriesCapable).searchSeries(query: query);
        state = state.updateState(
          books: results,
          loading: false,
          currentPage: 1,
          hasNextPage: _paginationCapable()?.hasNextPage ?? false,
          hasPreviousPage: false,
        );
        return;
      }

      final results = await parser.search(query: query);
      state = state.updateState(
        books: results,
        loading: false,
        currentPage: 1,
        hasNextPage: _paginationCapable()?.hasNextPage ?? false,
        hasPreviousPage: false,
      );
    } catch (e) {
      state = state.updateState(loading: false, error: e.toString());
    }
  }

  /// Scrape the provider's catalogue (CatalogCapable.getCatalogue).
  Future<void> loadCatalogue({String? query}) async {
    final capable = _catalogueCapable();
    if (capable == null) return;

    state = state.updateState(loading: true, clearError: true);
    try {
      final entries = await capable.getCatalogue(query: query);
      state = state.updateState(catalogue: entries, loading: false);
    } catch (e) {
      state = state.updateState(loading: false, error: e.toString());
    }
  }

  /// Walk to the next result page (PaginationCapable.nextPage).
  Future<void> nextPage() async {
    final capable = _paginationCapable();
    if (capable == null || !capable.hasNextPage) return;

    state = state.updateState(loading: true, clearError: true);
    try {
      final results = await capable.nextPage();
      state = state.updateState(
        books: results,
        loading: false,
        currentPage: capable.currentPage,
        hasNextPage: capable.hasNextPage,
        hasPreviousPage: capable.hasPreviousPage,
      );
    } catch (e) {
      state = state.updateState(loading: false, error: e.toString());
    }
  }

  /// Walk to the previous result page (PaginationCapable.previousPage).
  Future<void> previousPage() async {
    final capable = _paginationCapable();
    if (capable == null || !capable.hasPreviousPage) return;

    state = state.updateState(loading: true, clearError: true);
    try {
      final results = await capable.previousPage();
      state = state.updateState(
        books: results,
        loading: false,
        currentPage: capable.currentPage,
        hasNextPage: capable.hasNextPage,
        hasPreviousPage: capable.hasPreviousPage,
      );
    } catch (e) {
      state = state.updateState(loading: false, error: e.toString());
    }
  }

  /// Resolve the volumes/issues/chapters behind a series or catalogue entry
  /// (SeriesCapable.getVolumes / CatalogCapable.getCatalogBooks).
  Future<List<VolumeInfo>> getVolumes(String url) async {
    if (state.subMode == SearchSubMode.catalogue && _parser is CatalogCapable) {
      return await (_parser as CatalogCapable).getCatalogBooks(catalogUrl: url);
    }
    if (_parser is SeriesCapable) {
      return await (_parser as SeriesCapable).getVolumes(seriesUrl: url);
    }
    return const [];
  }

  /// Turn a result/detail URL into a downloadable file URL when the parser
  /// supports it (DownloadUrlResolver), otherwise pass through.
  Future<String> resolveDownloadUrl(String url) async {
    if (_parser is DownloadUrlResolver) {
      try {
        return await (_parser as DownloadUrlResolver).resolveDownloadUrl(url);
      } catch (_) {
        return url;
      }
    }
    return url;
  }

  /// Whether the active volume flow needs the manga chapter pipeline rather
  /// than the generic file downloader.
  bool get isManga => parser.id == 'manga';

  PaginationCapable? _paginationCapable() =>
      _parser is PaginationCapable ? _parser as PaginationCapable : null;

  CatalogCapable? _catalogueCapable() =>
      _parser is CatalogCapable ? _parser as CatalogCapable : null;
}

final DownloadStateProvider =
    NotifierProvider<DownloadNotifier, DownloadState>(DownloadNotifier.new);
