import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:riverpod/riverpod.dart';

/// The downloads under way and the failed ones, an item each. The ids are
/// fixed, so a closed "failed" banner also hides failures that come later,
/// until no failed job is left.
final downloadActivityProvider = Provider<List<ActivityItem>>((ref) {
  final jobs = ref.watch(downloadManagerListenableProvider).state.jobs;
  final paused = ref.watch(streamsUnavailableNowProvider);
  final pending = [
    for (final job in jobs)
      if (job.isPending) job,
  ];
  final failed = jobs.where((job) => job.isFailed).length;
  final count = countText(pending.length, '1 track', 'tracks');
  return [
    if (pending.isNotEmpty)
      ActivityItem(
        id: 'download:active',
        kind: ActivityKind.download,
        severity: ActivitySeverity.info,
        title: paused ? 'Download paused: $count' : 'Downloading $count',
        destination: const OpenDownloads(),
        endedTitle: 'Downloads ended',
        isWork: true,
        progress: paused ? null : _pendingProgress(pending),
      ),
    if (failed > 0)
      ActivityItem(
        id: 'download:failed',
        kind: ActivityKind.download,
        severity: ActivitySeverity.error,
        title: countText(failed, '1 download failed', 'downloads failed'),
        destination: const OpenDownloads(),
        endedTitle: 'No failed downloads left',
        isWork: false,
      ),
  ];
});

/// Known only for a single active job.
double? _pendingProgress(List<DownloadJob> pending) {
  if (pending.length != 1) return null;
  final status = pending.single.status;
  return status is Active ? status.knownProgress : null;
}
