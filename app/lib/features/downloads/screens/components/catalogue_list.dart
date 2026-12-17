import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ps_books/features/downloads/models/capabilities.dart';
import 'package:ps_books/features/downloads/models/series_models.dart';
import 'package:ps_books/features/downloads/screens/series_download_view.dart';
import 'package:ps_books/features/downloads/state/download_state.dart';

/// The catalogue view: the list of book collections a CatalogCapable parser
/// scraped (Standard Ebooks collections, Gutenberg bookshelves).
///
/// Shown automatically when the user selects a catalogue-capable chip — the
/// page calls the parser's `getCatalogue` and displays the entries here.
/// Tapping an entry scrapes the books inside and opens the shared series
/// download view; downloads from there are filed as Series Books.
class CatalogueList extends ConsumerWidget {
  final List<CatalogEntry> entries;

  const CatalogueList({super.key, required this.entries});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (entries.isEmpty) {
      return const Center(
        child: Text('No collections found'),
      );
    }

    return ListView.separated(
      itemCount: entries.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final entry = entries[index];
        return ListTile(
          leading: const Icon(Icons.collections_bookmark_outlined),
          title: Text(
            entry.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: entry.description != null
              ? Text(
                  entry.description!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                )
              : null,
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _openCatalogBooks(context, ref, entry),
        );
      },
    );
  }

  Future<void> _openCatalogBooks(
    BuildContext context,
    WidgetRef ref,
    CatalogEntry entry,
  ) async {
    final notifier = ref.read(DownloadStateProvider.notifier);

    // Show a lightweight progress indicator while the collection is scraped.
    final messenger = ScaffoldMessenger.of(context);
    final loading = SnackBar(
      content: Text('Opening "${entry.title}"…'),
      duration: const Duration(seconds: 2),
    );
    messenger.showSnackBar(loading);

    try {
      final volumes = await notifier.getVolumes(entry.url);
      if (!context.mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => SeriesDownloadView(
            seriesModel: SeriesModel(
              id: entry.id,
              title: entry.title,
              detailUrl: entry.url,
              kind: SeriesEntryKind.series,
            ),
            volumes: volumes,
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not open collection: $e')),
      );
    }
  }
}
