import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_download_manager/flutter_download_manager.dart';
import 'package:ps_books/features/downloads/models/series_models.dart';
import 'package:ps_books/features/downloads/screens/components/download_actions.dart';
import 'package:ps_books/features/downloads/screens/components/pagination_controls.dart';
import 'package:ps_books/features/downloads/screens/series_download_view.dart';
import 'package:ps_books/features/downloads/state/download_progress_state.dart';
import 'package:ps_books/features/downloads/state/download_state.dart';

/// The result card grid for keyword searches (books, series, manga).
///
/// Tap behaviour comes from [SeriesModel.kind]:
///  * [SeriesEntryKind.singleBook] → direct download
///  * [SeriesEntryKind.series]     → resolve volumes first, then open the
///                                   series download view
class ResultsGrid extends ConsumerWidget {
  final List<SeriesModel> books;

  const ResultsGrid({super.key, required this.books});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(downloadProgressProvider, (prev, next) {
      if (prev == null) return;
      for (final entry in next.downloads.entries) {
        final prevTask = prev.downloads[entry.key];
        if (prevTask != null &&
            prevTask.status != DownloadStatus.completed &&
            entry.value.status == DownloadStatus.completed) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${entry.value.fileName} has downloaded')),
          );
        }
      }
    });

    return Column(
      children: [
        Expanded(
          child: GridView.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: _getCrossAxisCount(context),
              mainAxisSpacing: 10,
              childAspectRatio: 200 / 300,
            ),
            itemCount: books.length,
            itemBuilder: (context, index) {
              final book = books[index];
              return _BookCard(book: book);
            },
          ),
        ),
        // Pagination sits at the bottom of the list, like a website.
        const PaginationControls(),
      ],
    );
  }

  int _getCrossAxisCount(BuildContext context) {
    double width = MediaQuery.of(context).size.width;
    if (width > 1200) return 5;
    if (width > 800) return 4;
    if (width > 600) return 3;
    if (width > 400) return 2;
    return 2;
  }
}

class _BookCard extends ConsumerWidget {
  final SeriesModel book;

  const _BookCard({required this.book});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final String? coverUrl = (book.isbn != null && book.isbn!.isNotEmpty)
        ? 'https://covers.openlibrary.org/b/isbn/${book.isbn![0]}-L.jpg?default=false'
        : book.coverUrl;

    final isSeries = book.kind == SeriesEntryKind.series;

    return SizedBox.expand(
      child: Card(
        clipBehavior: Clip.antiAlias,
        elevation: 3,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: coverUrl != null
                  ? Image.network(
                      coverUrl,
                      fit: BoxFit.cover,
                      errorBuilder: (context, error, stackTrace) =>
                          const _CardFallbackBackground(),
                    )
                  : const _CardFallbackBackground(),
            ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.1),
                      Colors.black.withValues(alpha: 0.5),
                      Colors.black.withValues(alpha: 0.95),
                    ],
                    stops: const [0.0, 0.4, 0.85],
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: Padding(
                padding: const EdgeInsets.all(12.0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const Spacer(),
                    Text(
                      book.title,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        _buildMiniBadge(
                          book.extension.toUpperCase(),
                          Colors.deepPurple.shade700,
                        ),
                        if (book.year != null && book.year!.trim().isNotEmpty)
                          _buildMiniBadge(book.year!, Colors.grey.shade800),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Language: ${book.language} • Size: ${book.size}',
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.grey.shade300,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: IconButton.filled(
                style: IconButton.styleFrom(
                  backgroundColor: Colors.black.withValues(alpha: 0.5),
                  foregroundColor: Colors.white,
                ),
                onPressed: () async {
                  if (isSeries) {
                    _openSeriesDownload(context, ref, book);
                  } else {
                    await downloadEntry(
                      context,
                      ref,
                      url: book.detailUrl,
                      title: book.title,
                    );
                  }
                },
                icon: Icon(
                  isSeries
                      ? Icons.collections_bookmark
                      : Icons.file_download_outlined,
                  size: 20,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openSeriesDownload(BuildContext context, WidgetRef ref, SeriesModel book) async {
    final notifier = ref.read(DownloadStateProvider.notifier);
    try {
      final volumes = await notifier.getVolumes(book.detailUrl);
      if (!context.mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => SeriesDownloadView(
            seriesModel: book,
            volumes: volumes,
          ),
        ),
      );
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not open series: $e')),
        );
      }
    }
  }
}

class _CardFallbackBackground extends StatelessWidget {
  const _CardFallbackBackground();

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Colors.blueGrey.shade900, Colors.grey.shade900],
        ),
      ),
      child: Center(
        child: Icon(
          Icons.book_outlined,
          size: 48,
          color: Colors.white.withValues(alpha: 0.15),
        ),
      ),
    );
  }
}

Widget _buildMiniBadge(String label, Color backgroundColor) {
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: backgroundColor,
      borderRadius: BorderRadius.circular(4),
    ),
    child: Text(
      label,
      style: const TextStyle(
        color: Colors.white,
        fontSize: 10,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}
