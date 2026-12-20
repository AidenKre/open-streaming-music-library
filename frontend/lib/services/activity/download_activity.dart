import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download_providers.dart';

/// At most two items from the download manager's queue, live, in this order,
/// both to `OpenDownloads`.
///
/// - Queued or active jobs: id `download:active`, info,
///   "Downloading 1 track" / "Downloading 3 tracks". Progress is known only
///   when that is a single active job that has reported some (above 0: a job
///   starts at 0 before anything is known); otherwise null.
/// - Failed jobs: id `download:failed`, error,
///   "1 download failed" / "3 downloads failed", no progress.
final downloadActivityProvider = Provider<List<ActivityItem>>((ref) {
  final jobs = ref.watch(downloadManagerListenableProvider).state.jobs;
  final pending = [
    for (final job in jobs)
      if (job.isQueued || job.isActive) job,
  ];
  final failed = jobs.where((job) => job.isFailed).length;
  return [
    if (pending.isNotEmpty)
      ActivityItem(
        id: 'download:active',
        kind: ActivityKind.download,
        severity: ActivitySeverity.info,
        title: 'Downloading ${countText(pending.length, '1 track', 'tracks')}',
        destination: const OpenDownloads(),
        progress: _pendingProgress(pending),
      ),
    if (failed > 0)
      ActivityItem(
        id: 'download:failed',
        kind: ActivityKind.download,
        severity: ActivitySeverity.error,
        title: countText(failed, '1 download failed', 'downloads failed'),
        destination: const OpenDownloads(),
      ),
  ];
});

double? _pendingProgress(List<DownloadJob> pending) {
  if (pending.length != 1) return null;
  final status = pending.single.status;
  if (status is! Active || status.progress <= 0) return null;
  return status.progress;
}
