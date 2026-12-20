import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/activity/activity_item.dart';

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
final deletionActivityProvider = Provider<List<ActivityItem>>(
  (ref) => throw UnimplementedError(),
);
