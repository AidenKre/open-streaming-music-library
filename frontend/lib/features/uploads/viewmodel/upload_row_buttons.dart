import 'package:frontend/features/uploads/viewmodel/uploads_state.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

/// What the row of [upload] offers now, in the order it is drawn.
List<UploadRowButton> uploadRowButtons(
  UploadIntentRecord upload,
  UploadsOverview overview, {
  required bool hasFileManager,
}) {
  // A file of an archive is listed under the archive, never as a row.
  if (upload.parentItemUuid != null) return const [];
  final row = overview.rowFor(upload);
  return [
    for (final action in UploadRowAction.values)
      if (switch (action) {
            UploadRowAction.reviewTags => (
              row.offersReviewTags,
              row.canReviewTags,
            ),
            UploadRowAction.retry => (row.offersRetry, row.canRetry),
            UploadRowAction.reselectFile => (
              row.offersReselect,
              row.canReselect,
            ),
            UploadRowAction.showFiles => (
              row.offersChildren,
              row.canOpenChildren,
            ),
            UploadRowAction.uploadAnyway => (
              offersUploadAnyway(
                upload.state,
                bytesHere: upload.bytesOnThisDevice,
              ),
              true,
            ),
            UploadRowAction.showFile => (
              offersShowFile(
                upload.state,
                upload.lastErrorCode,
                sourcePath: upload.sourcePath,
                hasFileManager: hasFileManager,
                waitsForFolder: _waitsForFolder(upload, overview),
              ),
              true,
            ),
            UploadRowAction.cancel => (row.offersCancel, row.canCancel),
            UploadRowAction.dismiss => (
              UploadStateGroup.ended.contains(upload.state),
              true,
            ),
          }
          case (true, final isOn))
        UploadRowButton(action, isOn: isOn),
  ];
}

bool _waitsForFolder(UploadIntentRecord upload, UploadsOverview overview) =>
    overview.runs.any(
      (run) => run.runId == upload.runId && run.offersFolderPick,
    );
