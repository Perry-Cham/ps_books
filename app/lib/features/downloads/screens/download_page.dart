import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ps_books/features/downloads/screens/components/catalogue_list.dart';
import 'package:ps_books/features/downloads/screens/components/downloads_dialog.dart';
import 'package:ps_books/features/downloads/screens/components/provider_chips.dart';
import 'package:ps_books/features/downloads/screens/components/results_grid.dart';
import 'package:ps_books/features/downloads/screens/components/sub_filter_bar.dart';
import 'package:ps_books/features/downloads/state/download_state.dart';
import 'package:ps_books/features/downloads/services/provider_registry.dart';

/// The Discover page — entry point of the download feature
/// (go_router route: /download).
///
/// Layout, top to bottom:
///   [ search bar ]
///   [ provider chips ]        — capability driven (catalogue badge)
///   [ sub-filter ]            — only when the parser has several result
///                               spaces (libgen: Books/Series,
///                               steb/gutenberg: Catalogue/Books)
///   [ body ]                  — loading / catalogue list / result grid
///                               (+ pagination footer when the parser
///                               implements PaginationCapable)
class DownloadSearch extends ConsumerStatefulWidget {
  const DownloadSearch({super.key, this.query});

  final String? query;

  @override
  ConsumerState<DownloadSearch> createState() => DownloadSearchState();
}

class DownloadSearchState extends ConsumerState<DownloadSearch> {
  @override
  void initState() {
    super.initState();
    if (widget.query != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _searchBooks(ref, widget.query!);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Discover'),
        actions: [
          IconButton(
            onPressed: () {
              showDialog(
                context: context,
                builder: (context) => const DownloadsDisplay(),
              );
            },
            tooltip: 'Downloads & history',
            icon: const Icon(Icons.download_sharp),
          ),
        ],
      ),
      body: const Page(),
    );
  }
}

class Page extends ConsumerWidget {
  const Page({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final downloadState = ref.watch(DownloadStateProvider);

    return Column(
      children: [
        Center(
          child: SizedBox(width: 400, height: 80, child: const DownloadSearchBar()),
        ),
        const ProviderChips(),
        const SubFilterBar(),
        if (downloadState.error != null)
          Padding(
            padding: const EdgeInsets.all(8.0),
            child: Text(
              'Error: ${downloadState.error}',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Expanded(child: _buildBody(downloadState)),
      ],
    );
  }

  Widget _buildBody(DownloadState state) {
    if (state.loading == true) return const LoadingResults();

    // Catalogue sub-mode: the collection list a CatalogCapable parser scraped.
    if (state.subMode == SearchSubMode.catalogue) {
      final entries = state.catalogueEntries;
      if (entries == null) return const LoadingResults();
      return CatalogueList(entries: entries);
    }

    final results = state.searchResults;
    if (results != null && results.isNotEmpty) {
      return ResultsGrid(books: results);
    }

    return const EmptyResults();
  }
}

class DownloadSearchBar extends ConsumerStatefulWidget {
  const DownloadSearchBar({super.key});

  @override
  ConsumerState<DownloadSearchBar> createState() => _DownloadSearchBarState();
}

class _DownloadSearchBarState extends ConsumerState<DownloadSearchBar> {
  late final TextEditingController _searchController;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: TextFormField(
            controller: _searchController,
            onFieldSubmitted: (_) {
              _searchBooks(ref, _searchController.text);
            },
            decoration: InputDecoration(
              suffixIcon: IconButton(
                onPressed: () => _searchBooks(ref, _searchController.text),
                icon: const Icon(Icons.search),
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(20),
              ),
              label: const Text("Search"),
            ),
          ),
        ),
      ],
    );
  }
}

class LoadingResults extends StatelessWidget {
  const LoadingResults({super.key});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: const [
        CircularProgressIndicator(),
        SizedBox(height: 10),
        Text('Fetching The results For You'),
      ],
    );
  }
}

class EmptyResults extends StatelessWidget {
  const EmptyResults({super.key});

  @override
  Widget build(BuildContext context) {
    return const Center(
      child: Text('Your search results will appear'),
    );
  }
}

Future<void> _searchBooks(WidgetRef ref, String text) async {
  if (text.trim().isEmpty) return;

  final state = ref.read(DownloadStateProvider);

  // Catalogue sub-mode: the search box narrows the catalogue instead of
  // running a keyword search.
  if (state.subMode == SearchSubMode.catalogue) {
    await ref
        .read(DownloadStateProvider.notifier)
        .loadCatalogue(query: text);
    return;
  }

  await ref.read(DownloadStateProvider.notifier).search(text);
}
