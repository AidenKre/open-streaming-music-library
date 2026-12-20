import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';

/// One item per delete job of `DeleteJobsManager.jobs`, live; none for a
/// completed job.
///
/// id `deletion:<operationUuid>`, destination `OpenDeletionJobs`. In the
/// titles, {tracks} is "1 track", "3 tracks" (`formatCount`), or "tracks"
/// when the count is 0; the count is the job's targets, or its items while it
/// has no targets.
///
/// - submitting, accepted, running: info, "Deleting {tracks}"
/// - unconfirmed: warning, "Checking on a deletion of {tracks}"
/// - unknown: warning, "Result unknown for a deletion of {tracks}"
/// - partial: warning, "Some of {tracks} were not deleted"
/// - rejected, failed: error, "Could not delete {tracks}"
///
/// Progress, for accepted and running only: the share of items that are
/// neither pending, running nor unrecognized; null without items. Null in
/// every other phase.
final deletionActivityProvider = Provider<List<ActivityItem>>((ref) {
  final manager = ref.watch(deleteJobsManagerProvider);
  void onChange() => ref.invalidateSelf();
  manager.jobs.addListener(onChange);
  ref.onDispose(() => manager.jobs.removeListener(onChange));
  return [
    for (final job in manager.jobs.value.values)
      if (_severityAndTitle(job.phase) case (final severity, final title)?)
        _itemFor(job, severity, title),
  ];
});

/// The severity and the title of a job in [phase]; null for a completed job,
/// which has no item.
(ActivitySeverity, String)? _severityAndTitle(DeleteJobPhase phase) =>
    switch (phase) {
      DeleteJobPhase.submitting ||
      DeleteJobPhase.accepted ||
      DeleteJobPhase.running => (ActivitySeverity.info, 'Deleting {tracks}'),
      DeleteJobPhase.unconfirmed => (
        ActivitySeverity.warning,
        'Checking on a deletion of {tracks}',
      ),
      DeleteJobPhase.unknown => (
        ActivitySeverity.warning,
        'Result unknown for a deletion of {tracks}',
      ),
      DeleteJobPhase.partial => (
        ActivitySeverity.warning,
        'Some of {tracks} were not deleted',
      ),
      DeleteJobPhase.rejected || DeleteJobPhase.failed => (
        ActivitySeverity.error,
        'Could not delete {tracks}',
      ),
      DeleteJobPhase.completed => null,
    };

ActivityItem _itemFor(DeleteJob job, ActivitySeverity severity, String title) =>
    ActivityItem(
      id: 'deletion:${job.operationUuid}',
      kind: ActivityKind.deletion,
      severity: severity,
      title: title.replaceFirst('{tracks}', _tracks(job)),
      destination: const OpenDeletionJobs(),
      progress: _progress(job),
    );

String _tracks(DeleteJob job) {
  final count = job.targets.isNotEmpty ? job.targets.length : job.items.length;
  return count == 0 ? 'tracks' : countText(count, '1 track', 'tracks');
}

double? _progress(DeleteJob job) {
  final running =
      job.phase == DeleteJobPhase.accepted ||
      job.phase == DeleteJobPhase.running;
  if (!running || job.items.isEmpty) return null;
  final finished = job.items
      .where(
        (item) =>
            item.status != DeleteItemStatus.pending &&
            item.status != DeleteItemStatus.running &&
            item.status != DeleteItemStatus.unrecognized,
      )
      .length;
  return finished / job.items.length;
}
