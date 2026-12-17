import 'dart:io';

import 'package:flutter_download_manager/flutter_download_manager.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:ps_books/features/downloads/services/download_history.dart';
import 'package:ps_books/features/downloads/services/downloader.dart';

/// One row in the "Active" tab of the downloads dialog.
class DownloadTaskInfo {
  final String url;
  final String fileName;
  final double progress;
  final DownloadStatus status;

  const DownloadTaskInfo({
    required this.url,
    required this.fileName,
    this.progress = 0.0,
    this.status = DownloadStatus.queued,
  });

  DownloadTaskInfo copyWith({
    double? progress,
    DownloadStatus? status,
  }) {
    return DownloadTaskInfo(
      url: url,
      fileName: fileName,
      progress: progress ?? this.progress,
      status: status ?? this.status,
    );
  }
}

class DownloadProgressState {
  final Map<String, DownloadTaskInfo> downloads;

  const DownloadProgressState({this.downloads = const {}});

  List<DownloadTaskInfo> get downloadList => downloads.values.toList();
}

class DownloadProgressNotifier extends Notifier<DownloadProgressState> {
  @override
  DownloadProgressState build() => const DownloadProgressState();

  /// Queue a download. [seriesContext] marks the download as belonging to a
  /// series / catalogue so the finished file is filed as a "Series Book".
  Future<void> startDownload(
    String url,
    String fileName, {
    SeriesDownloadContext? seriesContext,
  }) async {
    if (state.downloads.containsKey(url)) return;

    final d = await getApplicationDocumentsDirectory();
    final booksDir = Directory('${d.path}/Books');
    await booksDir.create(recursive: true);
    final savePath = '${booksDir.path}/$fileName';

    final task = await downloadManager.addDownload(url, savePath);
    if (task == null) return;

    state = DownloadProgressState(downloads: {
      ...state.downloads,
      url: DownloadTaskInfo(url: url, fileName: fileName),
    });

    task.progress.addListener(() {
      final info = state.downloads[url];
      if (info != null) {
        state = DownloadProgressState(downloads: {
          ...state.downloads,
          url: info.copyWith(progress: task.progress.value),
        });
      }
    });

    task.status.addListener(() async {
      final info = state.downloads[url];
      if (info == null) return;

      state = DownloadProgressState(downloads: {
        ...state.downloads,
        url: info.copyWith(status: task.status.value),
      });

      if (task.status.value == DownloadStatus.completed) {
        try {
          await processDownloadedBook(savePath, seriesContext: seriesContext);
        } finally {
          // Success wipes any stale failure record for this URL.
          await downloadHistoryStore.recordSuccess(url);
          _refreshHistory();
          Future.delayed(const Duration(seconds: 3), () {
            _removeTask(url);
          });
        }
      } else if (task.status.value == DownloadStatus.failed) {
        // The whole point of the download history: instead of letting the
        // failure vanish, crawl what the download manager left on disk
        // (partial bytes + multi-part byte ranges) and persist it.
        final evidence = crawlFailureEvidence(
          url: url,
          fileName: fileName,
          savePath: savePath,
          error: 'Download failed',
        );
        await downloadHistoryStore.recordFailure(evidence);
        _refreshHistory();
        Future.delayed(const Duration(seconds: 3), () {
          _removeTask(url);
        });
      } else if (task.status.value == DownloadStatus.canceled) {
        _removeTask(url);
      }
    });
  }

  /// Re-queue a failed download from the history. flutter_download_manager
  /// resumes from the `.partial` prefix / `.download.parts` byte ranges that
  /// are still on disk, so retry continues where the failure happened.
  Future<void> retryDownload(FailedDownloadRecord record) async {
    // Stale task from the failed attempt must not be reused.
    await downloadManager.removeDownload(record.url);
    _removeTask(record.url);

    final fileName = record.savePath != null
        ? record.savePath!.split('/').last
        : record.fileName;
    await startDownload(record.url, fileName);
  }

  void _removeTask(String url) {
    final map = Map<String, DownloadTaskInfo>.from(state.downloads);
    map.remove(url);
    state = DownloadProgressState(downloads: map);
  }

  void cancelDownload(String url) {
    downloadManager.cancelDownload(url);
    _removeTask(url);
  }

  void _refreshHistory() {
    // Best effort — refresh the history list if its notifier is alive.
    try {
      ref.read(downloadHistoryProvider.notifier).refresh();
    } catch (_) {
      // The history provider may not be instantiated yet; next read will.
    }
  }
}

/// Watchable view over the failed-download catalog. The dialog renders this;
/// mutations (retry/remove/clear) go through the store and refresh here.
class DownloadHistoryNotifier extends AsyncNotifier<List<FailedDownloadRecord>> {
  @override
  Future<List<FailedDownloadRecord>> build() async {
    // NOTE: deliberately NOT listening to downloadProgressProvider here —
    // progress ticks fire constantly and each one would re-read the history
    // file. Mutations (recordFailure / recordSuccess / retry / remove) call
    // refresh() explicitly instead.
    return downloadHistoryStore.failedDownloads();
  }

  Future<void> refresh() async {
    state = AsyncData(await downloadHistoryStore.failedDownloads());
  }

  /// Re-queue a failed download. Resumes from the partial bytes / parts
  /// metadata still on disk.
  Future<void> retry(FailedDownloadRecord record) async {
    await ref.read(downloadProgressProvider.notifier).retryDownload(record);
    await downloadHistoryStore.recordSuccess(record.url);
    await refresh();
  }

  Future<void> remove(String url) async {
    await downloadHistoryStore.remove(url);
    await refresh();
  }

  Future<void> clearAll() async {
    await downloadHistoryStore.clear();
    await refresh();
  }
}

final downloadHistoryProvider =
    AsyncNotifierProvider<DownloadHistoryNotifier, List<FailedDownloadRecord>>(
  DownloadHistoryNotifier.new,
);

final downloadProgressProvider =
    NotifierProvider<DownloadProgressNotifier, DownloadProgressState>(
  DownloadProgressNotifier.new,
);
