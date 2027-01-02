import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/announced_upload.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';

/// The allocation body of one batch, the only builder of it: the
/// preparation freezes it when the batch is stored, and the pass rebuilds it
/// from the stored rows after a kill between the two, so the two never
/// differ. The items are listed by their selection index. [run] may be
/// absent (an intent with no run, or a run whose row is gone): the body is
/// then that of an upload that is reviewed. [importDuplicates]: an upload of
/// a file the library is known to have.
AllocationRequest allocationRequestOf(
  UploadRun? run,
  List<AnnouncedUpload> files, {
  bool importDuplicates = false,
}) {
  final sorted = [...files]
    ..sort((a, b) => a.selectionIndex.compareTo(b.selectionIndex));
  return AllocationRequest(
    batchUuid: sorted.first.batchUuid,
    autoImport: importDuplicates || (run?.autoImport ?? false),
    importDuplicates: importDuplicates,
    items: [
      for (final i in sorted)
        AllocationItem(
          itemUuid: i.itemUuid,
          filename: i.displayName,
          byteLength: i.descriptor!.length,
          sha256: i.descriptor!.sha256,
        ),
    ],
  );
}

/// Stores [request] as the batch's allocation still to be sent. The same body
/// stored before is left as it is; another one throws [SubmissionConflict].
Future<void> freezeAllocation(
  DurableSubmission submissions,
  String bindingToken,
  AllocationRequest request,
) => submissions.prepare(
  kind: uploadAllocationSubmissionKind,
  operationUuid: request.batchUuid,
  frozenBodyJson: request.toFrozenJson(),
  bindingToken: bindingToken,
);
