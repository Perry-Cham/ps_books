import 'package:flutter/material.dart';
import 'package:flutter_download_manager/flutter_download_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ps_books/features/downloads/services/download_history.dart';
import 'package:ps_books/features/downloads/state/download_progress_state.dart';

/// The downloads dialog with two tabs:
///
///  * **Active** — live download queue (progress bars, cancel).
///  * **History** — the failed-download catalog. Every failed download is
///    recorded with its link, the bytes that made it to disk and the
///    multi-part byte-range metadata, and can be retried (resuming from the
///    partial data still on disk) or dismissed.
class DownloadsDisplay extends ConsumerStatefulWidget {
  const DownloadsDisplay({super.key});

  @override
  ConsumerState<DownloadsDisplay> createState() => _DownloadsDisplayState();
}

class _DownloadsDisplayState extends ConsumerState<DownloadsDisplay> {
  @override
  Widget build(BuildContext context) {
    ref.listen(downloadProgressProvider, (prev, next) {
      if (prev != null && prev.downloads.isNotEmpty && next.downloads.isEmpty) {
        // Only auto-close while on the Active tab and history is empty.
        final controller = DefaultTabController.maybeOf(context);
        if ((controller?.index ?? 0) == 0) {
          Future.microtask(() {
            if (mounted && Navigator.of(context).canPop()) {
              Navigator.of(context).maybePop();
            }
          });
        }
      }
    });

    return AlertDialog(
      contentPadding: EdgeInsets.zero,
      content: SizedBox(
        width: 460,
        height: 480,
        child: DefaultTabController(
          length: 2,
          child: Column(
            children: [
              const TabBar(
                tabs: [
                  Tab(icon: Icon(Icons.download_outlined, size: 18), text: 'Active'),
                  Tab(icon: Icon(Icons.history, size: 18), text: 'History'),
                ],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    _ActiveDownloadsTab(),
                    _FailedHistoryTab(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// Active tab
// ─────────────────────────────────────────────────────────────

class _ActiveDownloadsTab extends ConsumerWidget {
  const _ActiveDownloadsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final downloads = ref.watch(downloadProgressProvider).downloadList;

    if (downloads.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.download_outlined, size: 48),
            SizedBox(height: 16),
            Text('No Downloads Yet'),
          ],
        ),
      );
    }

    return ListView.separated(
      itemCount: downloads.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final download = downloads[index];
        return _DownloadTile(download: download);
      },
    );
  }
}

class _DownloadTile extends ConsumerWidget {
  final DownloadTaskInfo download;

  const _DownloadTile({required this.download});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ListTile(
      title: Text(
        download.fileName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: _buildSubtitle(),
      trailing: _buildTrailing(context, ref),
    );
  }

  Widget _buildSubtitle() {
    switch (download.status) {
      case DownloadStatus.queued:
        return const Text('Queued');
      case DownloadStatus.downloading:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: download.progress,
                minHeight: 4,
              ),
            ),
            const SizedBox(height: 2),
            Text('${(download.progress * 100).toStringAsFixed(1)}%'),
          ],
        );
      case DownloadStatus.completed:
        return const Row(
          children: [
            Icon(Icons.check_circle, color: Colors.green, size: 16),
            SizedBox(width: 4),
            Text('Completed'),
          ],
        );
      case DownloadStatus.failed:
        return const Row(
          children: [
            Icon(Icons.error, color: Colors.red, size: 16),
            SizedBox(width: 4),
            Text('Failed — moved to history'),
          ],
        );
      case DownloadStatus.paused:
        return const Text('Paused');
      case DownloadStatus.canceled:
        return const Text('Canceled');
    }
  }

  Widget? _buildTrailing(BuildContext context, WidgetRef ref) {
    if (download.status == DownloadStatus.downloading ||
        download.status == DownloadStatus.queued) {
      return IconButton(
        icon: const Icon(Icons.cancel_outlined),
        onPressed: () {
          ref
              .read(downloadProgressProvider.notifier)
              .cancelDownload(download.url);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${download.fileName} cancelled')),
          );
        },
      );
    }
    return null;
  }
}

// ─────────────────────────────────────────────────────────────
// History tab (failed downloads)
// ─────────────────────────────────────────────────────────────

class _FailedHistoryTab extends ConsumerWidget {
  const _FailedHistoryTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final historyAsync = ref.watch(downloadHistoryProvider);

    return historyAsync.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Could not load history: $e')),
      data: (records) {
        if (records.isEmpty) {
          return const Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.task_alt, size: 48),
                SizedBox(height: 16),
                Text('No failed downloads'),
                SizedBox(height: 4),
                Text(
                  'Failed downloads are kept here with their\nlinks and partial byte data so you can retry them.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ],
            ),
          );
        }

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('${records.length} failed',
                      style: const TextStyle(fontSize: 12, color: Colors.grey)),
                  TextButton.icon(
                    onPressed: () {
                      ref.read(downloadHistoryProvider.notifier).clearAll();
                    },
                    icon: const Icon(Icons.clear_all, size: 16),
                    label: const Text('Clear'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView.separated(
                itemCount: records.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) =>
                    _FailedRecordTile(record: records[index]),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _FailedRecordTile extends ConsumerWidget {
  final FailedDownloadRecord record;

  const _FailedRecordTile({required this.record});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress = record.progress;
    final parts = record.parts ?? const <DownloadPartMeta>[];
    final incompleteParts = parts.where((p) => !p.isComplete).length;

    return ExpansionTile(
      dense: true,
      leading: const Icon(Icons.error_outline, color: Colors.red, size: 22),
      title: Text(
        record.fileName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 14),
      ),
      subtitle: Text(
        _formatBytes(record.bytesDownloaded ?? 0) +
            (progress != null
                ? ' of ~${_formatBytes(record.totalFileSize!)}'
                : '') +
            (parts.isNotEmpty ? ' • $incompleteParts/${parts.length} parts incomplete' : ''),
        style: const TextStyle(fontSize: 11),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('URL: ${record.url}',
                    style: const TextStyle(fontSize: 10, color: Colors.grey)),
                if (record.error != null)
                  Text('Error: ${record.error}',
                      style: const TextStyle(fontSize: 10, color: Colors.grey)),
                Text(
                  'Attempted: ${_formatDate(record.attemptedAt)}',
                  style: const TextStyle(fontSize: 10, color: Colors.grey),
                ),
                if (parts.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  const Text('Byte-range parts (multi-part metadata):',
                      style: TextStyle(fontSize: 10)),
                  for (final p in parts)
                    Text(
                      '  part ${p.partIndex}: bytes ${p.startByte}-${p.endByte}, '
                      'got ${p.downloadedBytes} (${p.isComplete ? 'complete' : '${_formatBytes(p.remainingBytes)} left'})',
                      style: TextStyle(
                        fontSize: 10,
                        color: p.isComplete ? Colors.green : Colors.orange,
                      ),
                    ),
                ],
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton.icon(
                      onPressed: () {
                        ref
                            .read(downloadHistoryProvider.notifier)
                            .remove(record.url);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                              content: Text('${record.fileName} removed')),
                        );
                      },
                      icon: const Icon(Icons.delete_outline, size: 16),
                      label: const Text('Remove'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(
                      onPressed: () {
                        ref
                            .read(downloadHistoryProvider.notifier)
                            .retry(record);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                              content:
                                  Text('Retrying ${record.fileName}…')),
                        );
                      },
                      icon: const Icon(Icons.refresh, size: 16),
                      label: const Text('Retry'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  String _formatDate(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} '
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
