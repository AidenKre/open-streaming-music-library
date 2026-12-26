// The "Possible duplicates" rules of "Delete this copy".
// When it is blocked (the other copy may be the last) and what a pair's
// deletion status says. Model code: nothing from ui/.
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/deletion_text.dart';

extension PairKey on DuplicatePairDto {
  /// The one key of a pair: its two copies' UUIDs, in the server's order.
  String get key => '$uuidA|$uuidB';
}

/// The jobs that delete a copy of [pair], in [jobs]' order (oldest first).
List<DeleteJob> jobsDeletingCopyOf(
  DuplicatePairDto pair,
  Iterable<DeleteJob> jobs,
) => [
  for (final j in jobs)
    if (j.targets.any((t) => t.uuidId == pair.uuidA || t.uuidId == pair.uuidB))
      j,
];

DeleteJobItem? _itemOf(DeleteJob job, String uuid) {
  for (final i in job.items) {
    if (i.uuid == uuid) return i;
  }
  return null;
}

/// Only a rejection, a job that is given up, or a finished one that positively
/// says this copy was not deleted (conflict, busy, failed), frees the pair.
/// Anything else, unrecognised outcomes included, keeps it blocked.
bool jobFreesCopy(DeleteJob job, String uuid) {
  if (job.phase == DeleteJobPhase.rejected || job.isGivenUp) return true;
  if (!job.phase.isTerminal) return false;
  final item = _itemOf(job, uuid);
  return item != null &&
      (item.status == DeleteItemStatus.conflict ||
          item.status == DeleteItemStatus.busy ||
          item.status == DeleteItemStatus.failed);
}

/// Plain words for the newest of [jobs] that deletes a copy of [pair]: the
/// copy's outcome, else the rejection, else the job's state; null when
/// there is none.
String? duplicateDeleteStatus(DuplicatePairDto pair, Iterable<DeleteJob> jobs) {
  final mine = jobsDeletingCopyOf(pair, jobs);
  if (mine.isEmpty) return null;
  final job = mine.last;
  for (final i in job.items) {
    if (i.uuid == pair.uuidA || i.uuid == pair.uuidB) {
      return deleteItemOutcomeText(i);
    }
  }
  if (job.phase == DeleteJobPhase.rejected) {
    return deletionErrorText(job.rejectionCode, sentence: job.rejectionMessage);
  }
  return jobPhaseText(job.phase);
}

/// A copy of [pair] is being deleted, or was: neither copy may be deleted
/// again (the other may be the last copy). [jobs] are the session's jobs by
/// operation. [unfinishedKnown]: the server's unfinished deletions were read
/// into [jobs]; until then a deletion made before a relaunch or on another
/// device may be one of them, so every pair is blocked.
bool duplicateDeleteBlocked(
  DuplicatePairDto pair, {
  required Map<String, DeleteJob> jobs,
  required bool unfinishedKnown,
}) {
  if (!unfinishedKnown) return true;
  for (final job in jobsDeletingCopyOf(pair, jobs.values)) {
    for (final t in job.targets) {
      if ((t.uuidId == pair.uuidA || t.uuidId == pair.uuidB) &&
          !jobFreesCopy(job, t.uuidId)) {
        return true;
      }
    }
  }
  return false;
}
