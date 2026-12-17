import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ps_books/features/downloads/services/provider_registry.dart';
import 'package:ps_books/features/downloads/state/download_state.dart';

/// The sub-filter row under the provider chips.
///
/// Rendered only when the selected parser supports more than one result
/// space (ParserRegistry.supportedSubModes):
///
///  * libgen    → [Books | Series]   — Series drives the libgen series index
///                                     (book series + comic series)
///  * steb      → [Catalogue | Books]
///  * gutenberg → [Catalogue | Books]
///  * manga     → nothing (single mode, flow unchanged)
class SubFilterBar extends ConsumerWidget {
  const SubFilterBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(DownloadStateProvider);
    final notifier = ref.read(DownloadStateProvider.notifier);

    final modes = ParserRegistry.supportedSubModes(notifier.parser);
    if (modes.length < 2) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SegmentedButton<SearchSubMode>(
            segments: modes
                .map((m) => ButtonSegment<SearchSubMode>(
                      value: m,
                      label: Text(_label(m)),
                      icon: Icon(_icon(m), size: 16),
                    ))
                .toList(),
            selected: {state.subMode},
            onSelectionChanged: (selection) {
              ref
                  .read(DownloadStateProvider.notifier)
                  .selectSubMode(selection.first);
            },
          ),
        ],
      ),
    );
  }

  String _label(SearchSubMode mode) {
    switch (mode) {
      case SearchSubMode.books:
        return 'Books';
      case SearchSubMode.series:
        return 'Series';
      case SearchSubMode.catalogue:
        return 'Catalogue';
    }
  }

  IconData _icon(SearchSubMode mode) {
    switch (mode) {
      case SearchSubMode.books:
        return Icons.menu_book_outlined;
      case SearchSubMode.series:
        return Icons.auto_stories_outlined;
      case SearchSubMode.catalogue:
        return Icons.collections_bookmark_outlined;
    }
  }
}
