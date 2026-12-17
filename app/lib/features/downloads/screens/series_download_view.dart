import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ps_books/features/downloads/models/series_models.dart';
import 'package:ps_books/features/downloads/screens/components/download_actions.dart';

/// Shared screen for every "list of volumes/issues/chapters/collection
/// books" flow: libgen book series, libgen comic series, manga chapters and
/// catalogue collections all render here.
///
/// Tapping a volume funnels through [downloadEntry], which:
///  * routes manga to the CBZ chapter pipeline,
///  * resolves detail-page URLs to real file URLs for the other parsers,
///  * carries the series context so the finished book is filed as a
///    "Series Book" in the library.
class SeriesDownloadView extends ConsumerWidget {
  final SeriesModel seriesModel;
  final List<VolumeInfo> volumes;

  const SeriesDownloadView({
    super.key,
    required this.seriesModel,
    required this.volumes,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(
        title: Text(seriesModel.title),
      ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Container(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  if (seriesModel.coverUrl != null)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.network(
                        seriesModel.coverUrl!,
                        width: 120,
                        height: 180,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Container(
                          width: 120,
                          height: 180,
                          color: Colors.grey.shade800,
                          child: const Icon(Icons.book, size: 48),
                        ),
                      ),
                    ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          seriesModel.title,
                          style: const TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${volumes.length} volumes',
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey.shade400,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (context, index) {
                final volume = volumes[index];
                return ListTile(
                  leading: const Icon(Icons.description),
                  title: Text(volume.label),
                  subtitle: Text(volume.id),
                  trailing: const Icon(Icons.file_download_outlined),
                  onTap: () => _downloadVolume(context, ref, volume),
                );
              },
              childCount: volumes.length,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _downloadVolume(
      BuildContext context, WidgetRef ref, VolumeInfo volume) async {
    await downloadEntry(
      context,
      ref,
      url: volume.chapterUrl,
      title: seriesModel.title,
      seriesTitle: seriesModel.title,
      coverUrl: seriesModel.coverUrl,
      volumeLabel: volume.label,
      isSeriesVolume: true,
    );
  }
}
