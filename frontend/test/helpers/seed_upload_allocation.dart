import 'package:drift/drift.dart' show Value;
import 'package:frontend/database/database.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';

import 'upload_manager_harness.dart';

/// The batch the seeded allocation belongs to.
const seededAllocationBatch = 'u-1';

/// The one item of the seeded batch.
const seededAllocationItem = 'u-2';

/// The allocation body as the app freezes it for [seededAllocationItem]:
/// written out by hand, in the order of `AllocationRequest.toJson`, so that
/// a change of the wire form shows as a mismatch with what the manager
/// rebuilds from the intent (`SubmissionConflict`).
const seededAllocationBody =
    '{"batch_uuid":"u-1","items":[{"item_uuid":"u-2","filename":"a.flac",'
    '"byte_length":3,"sha256":'
    '"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}]}';

/// Seeds what a first send of one file's allocation leaves behind: the
/// `allocating` intent [seededAllocationItem] of [seededAllocationBatch]
/// (a fixed descriptor, no run) and its `upload_allocation` submission with
/// [seededAllocationBody], in [state] (`prepared`: not sent yet; `sent`: a
/// send that may have reached the server). Nothing is hashed, written to
/// disk or sent. The harness's resources stay the harness's.
Future<void> seedOneUploadAllocation(
  UploadHarness h, {
  required SubmissionState state,
}) async {
  await h.store.insertAll(h.token, [
    const NewUploadIntent(
      itemUuid: seededAllocationItem,
      batchUuid: seededAllocationBatch,
      selectionIndex: 0,
      displayName: 'a.flac',
      descriptor: UploadSourceDescriptor(
        path: '/seeded/a.flac',
        length: 3,
        sha256:
            'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
        mtimeMs: 1,
      ),
    ),
  ], state: 'allocating');
  await DurableSubmission(
    db: h.db,
    binding: h.binding,
    clock: h.clock,
  ).prepare(
    kind: 'upload_allocation',
    operationUuid: seededAllocationBatch,
    frozenBodyJson: seededAllocationBody,
    bindingToken: h.token,
  );
  if (state != SubmissionState.prepared) {
    await (h.db.update(
      h.db.durableSubmissions,
    )..where((t) => t.operationUuid.equals(seededAllocationBatch))).write(
      DurableSubmissionsCompanion(state: Value(state.name)),
    );
  }
}
