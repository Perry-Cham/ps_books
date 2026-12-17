import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ps_books/features/downloads/state/download_state.dart';

/// The Previous / Next result-page control.
///
/// Rendered at the bottom of the result list (website style) whenever the
/// active parser implements PaginationCapable and its parser-specific
/// detection says a neighbouring page exists — exactly one of the two
/// buttons may be enabled at a time, both may be enabled mid-list.
class PaginationControls extends ConsumerWidget {
  const PaginationControls({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(DownloadStateProvider);

    // No pagination capability → no bar. This is the UI's only gate: the
    // parser decides *whether* pages exist.
    if (!state.canPaginate) return const SizedBox.shrink();
    if (!state.hasNextPage && !state.hasPreviousPage) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Tooltip(
            message: 'Previous page',
            triggerMode: TooltipTriggerMode.tap,
            child: IconButton.outlined(
              onPressed: state.hasPreviousPage
                  ? () =>
                      ref.read(DownloadStateProvider.notifier).previousPage()
                  : null,
              icon: const Icon(Icons.chevron_left),
            ),
          ),
          const SizedBox(width: 12),
          Text(
            'Page ${state.currentPage}',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          const SizedBox(width: 12),
          Tooltip(
            message: 'Next page',
            triggerMode: TooltipTriggerMode.tap,
            child: IconButton.outlined(
              onPressed: state.hasNextPage
                  ? () => ref.read(DownloadStateProvider.notifier).nextPage()
                  : null,
              icon: const Icon(Icons.chevron_right),
            ),
          ),
        ],
      ),
    );
  }
}
