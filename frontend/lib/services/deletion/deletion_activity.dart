import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/live_value.dart';
import 'package:riverpod/riverpod.dart';

/// One item for each delete job that has not completed and whose end is not
/// acknowledged.
final deletionActivityProvider = Provider<List<ActivityItem>>((ref) {
  final manager = ref.watch(deleteJobsManagerProvider);
  final acknowledged = liveValue(ref, manager.acknowledged);
  return [
    for (final job in liveValue(ref, manager.jobs).values)
      if (!acknowledged.contains(job.operationUuid))
        if (_severityAndTitle(job.phase, _tracks(job))
            case (final severity, final title)?)
          _itemFor(job, severity, title),
  ];
});

/// An acknowledged end is not told again as over.
final deletionWithdrawnIdsProvider = Provider<Set<String>>((ref) {
  final manager = ref.watch(deleteJobsManagerProvider);
  return {for (final op in liveValue(ref, manager.acknowledged)) _idOf(op)};
});

String _idOf(String operationUuid) => 'deletion:$operationUuid';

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

bool _isOutcome(DeleteJobPhase phase) => switch (phase) {
  DeleteJobPhase.submitting ||
  DeleteJobPhase.unconfirmed ||
  DeleteJobPhase.accepted ||
  DeleteJobPhase.running ||
  DeleteJobPhase.completed => false,
  DeleteJobPhase.unknown ||
  DeleteJobPhase.partial ||
  DeleteJobPhase.rejected ||
  DeleteJobPhase.failed => true,
};

ActivityItem _itemFor(DeleteJob job, ActivitySeverity severity, String title) =>
    ActivityItem(
      id: _idOf(job.operationUuid),
      kind: ActivityKind.deletion,
      severity: severity,
      title: title,
      destination: const OpenDeletionJobs(),
      // Only a job that completed stops being reported without being
      // acknowledged.
      endedTitle: 'Deleted ${_tracks(job)}',
      isWork: true,
      isOutcome: _isOutcome(job.phase),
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
