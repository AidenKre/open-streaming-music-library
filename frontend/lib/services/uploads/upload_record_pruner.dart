// The clean-up of the local records of uploads that ended long ago: which
// records a pass removes, and how old they are by then.
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_digest_cache.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_review_transport.dart';

/// How long the records of an ended upload are kept: the server's own
/// period (`UPLOAD_RETENTION_S`). Age is each row's `updated_at`.
const uploadRetention = Duration(days: 30);

/// Prunes the local records of uploads that ended more than
/// [uploadRetention] ago, and the remembered file digests hashed more than
/// [uploadDigestCacheRetention] ago.
class UploadRecordPruner {
  UploadRecordPruner({
    required UploadIntentStore intents,
    required DurableSubmission submissions,
    required Future<Set<String>?> Function() unfinishedDeletionJobs,
    required DateTime Function() now,
    UploadDigestCacheStore? digestCache,
  }) : _intents = intents,
       _submissions = submissions,
       _unfinishedDeletionJobs = unfinishedDeletionJobs,
       _now = now,
       _digestCache = digestCache;

  /// How often the upload manager runs a pass while it lives, after the one at
  /// its start; nothing is stored about when the last one ran.
  static const interval = Duration(days: 1);

  final UploadDigestCacheStore? _digestCache;

  final UploadIntentStore _intents;
  final DurableSubmission _submissions;
  final Future<Set<String>?> Function() _unfinishedDeletionJobs;
  final DateTime Function() _now;

  /// The kinds of the upload's request records: the allocation (operation
  /// id = batch uuid), the content transfer (= the intent's transfer
  /// operation id) and the review actions (= the intent's operation id).
  static final _uploadKinds = {
    uploadAllocationSubmissionKind,
    uploadContentSubmissionKind,
    ...ReviewActionKind.values.map((k) => k.submissionKind),
  };

  /// One pass: the ended intents and empty final runs first, then the
  /// upload request records no remaining intent or batch references, then
  /// the deletion records whose end is dealt with and whose job the server's
  /// list of unfinished jobs, read in this pass, does not name; when that list
  /// cannot be read, no deletion record is pruned. A pass stopped half-way
  /// leaves only records the next pass prunes.
  Future<void> runOnce(String bindingToken) async {
    final cutoff =
        _now().millisecondsSinceEpoch - uploadRetention.inMilliseconds;
    final referenced = await _intents.pruneEnded(
      bindingToken,
      updatedBeforeMs: cutoff,
    );
    await _submissions.pruneOlderThan(
      bindingToken: bindingToken,
      kinds: _uploadKinds,
      updatedBeforeMs: cutoff,
      keep: referenced.contains,
    );
    await _digestCache?.pruneHashedBefore(
      bindingToken,
      _now().millisecondsSinceEpoch - uploadDigestCacheRetention.inMilliseconds,
    );
    final unfinished = await _unfinishedDeletionJobs();
    if (unfinished == null) return;
    final toTell = await _submissions.endsNotDealtWith(
      bindingToken: bindingToken,
      kind: trackDeletionSubmissionKind,
    );
    final kept = {...unfinished, for (final end in toTell) end.operationUuid};
    await _submissions.pruneOlderThan(
      bindingToken: bindingToken,
      kinds: const {trackDeletionSubmissionKind},
      updatedBeforeMs: cutoff,
      keep: kept.contains,
    );
  }
}
