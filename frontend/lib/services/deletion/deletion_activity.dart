import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:riverpod/riverpod.dart';

/// One item for each delete job that has not completed.
final deletionActivityProvider = Provider<List<ActivityItem>>((ref) {
  final manager = ref.watch(deleteJobsManagerProvider);
  void onChange() => ref.invalidateSelf();
  manager.jobs.addListener(onChange);
  ref.onDispose(() => manager.jobs.removeListener(onChange));
  return [
    for (final job in manager.jobs.value.values)
      if (_severityAndTitle(job.phase, _tracks(job))
          case (final severity, final title)?)
        _itemFor(job, severity, title),
  ];
});

/// The severity and the title of a job in [phase] that deletes [tracks]; null
/// for a completed job, which has no item.
(ActivitySeverity, String)? _severityAndTitle(
  DeleteJobPhase phase,
  String tracks,
) => switch (phase) {
  DeleteJobPhase.submitting ||
  DeleteJobPhase.accepted ||
  DeleteJobPhase.running => (ActivitySeverity.info, 'Deleting $tracks'),
  DeleteJobPhase.unconfirmed => (
    ActivitySeverity.warning,
    'Checking on a deletion of $tracks',
  ),
  DeleteJobPhase.unknown => (
    ActivitySeverity.warning,
    'Result unknown for a deletion of $tracks',
  ),
  DeleteJobPhase.partial => (
    ActivitySeverity.warning,
    'Some of $tracks were not deleted',
  ),
  DeleteJobPhase.rejected ||
  DeleteJobPhase.failed => (ActivitySeverity.error, 'Could not delete $tracks'),
  DeleteJobPhase.completed => null,
};

ActivityItem _itemFor(DeleteJob job, ActivitySeverity severity, String title) =>
    ActivityItem(
      id: 'deletion:${job.operationUuid}',
      kind: ActivityKind.deletion,
      severity: severity,
      title: title,
      destination: const OpenDeletionJobs(),
      endedTitle: 'Deletion ended',
      isWork: true,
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
  final finished = job.items.where((item) => item.status.isTerminal).length;
  return finished / job.items.length;
}
