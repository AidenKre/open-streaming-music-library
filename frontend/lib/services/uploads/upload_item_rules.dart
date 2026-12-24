// The upload item states and the shared rules over them: the server's item
// states, the local intent states, the sets several places agree on, and the
// attention and review predicates. Pure model code: raw strings, no I/O,
// nothing from ui/.
import 'package:frontend/models/upload_filter.dart';

/// The states of an upload run (`upload_runs.state`), exactly the schema's
/// list.
abstract final class UploadRunState {
  static const preparing = 'preparing';
  static const needsFolder = 'needs_folder';
  static const sending = 'sending';
  static const stoppedAtLimit = 'stopped_at_limit';
  static const done = 'done';
  static const cancelled = 'cancelled';
}

/// The kinds of an upload run (`upload_runs.kind`), exactly the schema's list.
abstract final class UploadRunKind {
  static const files = 'files';
  static const folder = 'folder';
}

/// The label of a run of picked files; a folder's run has the folder's name.
const selectedFilesLabel = 'Selected files';

/// The server's item states (an upload item's `state`).
abstract final class ServerItemState {
  static const allocated = 'allocated';
  static const receiving = 'receiving';
  static const validating = 'validating';
  static const reviewReady = 'review_ready';
  static const committing = 'committing';
  static const imported = 'imported';
  static const duplicate = 'duplicate';
  static const expanded = 'expanded';
  static const failed = 'failed';
  static const duplicateConflict = 'duplicate_conflict';
  static const expired = 'expired';
  static const cancelled = 'cancelled';
}

/// The local states an upload intent's `last_state` holds besides the
/// server's own item states.
abstract final class UploadIntentState {
  static const allocating = 'allocating';
  static const allocated = 'allocated';
  static const transferring = 'transferring';
  static const sourceChanged = 'source_changed';
  static const needsReselect = 'needs_reselect';
  static const rejected = 'rejected';
  static const cancelling = 'cancelling';
  static const reviewSubmitted = 'review_submitted';

  /// An adopted item that still needs its bytes: they are on the device it
  /// was picked on, never sent from here. Cancel only.
  static const onOtherDevice = 'on_other_device';

  /// The states in which an item still needs its bytes (the server's
  /// `allocated`, the local `transferring`); a transfer's outcome is written
  /// only over these. [awaitingOrReceivingBytesStates] adds `receiving`.
  static const awaitingBytes = {allocated, transferring};
}

/// Ended item states: nothing is left to do. An Uploads row in one of them
/// offers Dismiss. An unpacked ZIP and a failed file are not ended: the
/// server's list brings them back once this device holds no record of them.
const endedStates = {
  ServerItemState.imported,
  ServerItemState.duplicate,
  ServerItemState.cancelled,
  ServerItemState.expired,
};

/// The item needs a decision in the review.
const reviewableStates = {
  ServerItemState.reviewReady,
  ServerItemState.duplicateConflict,
};

/// States of an adopted row that read as sent by another device while its
/// upload's files are seen arriving (besides `receiving`, always).
const otherDeviceWaitingStates = {
  UploadIntentState.onOtherDevice,
  ServerItemState.allocated,
  UploadIntentState.transferring,
};

/// The states of a file that needs its bytes from this device.
const needsBytesHereStates = {
  UploadIntentState.allocating,
  UploadIntentState.needsReselect,
  ServerItemState.allocated,
  UploadIntentState.transferring,
};

/// The states of a file still waiting for its bytes: a stored row that
/// takes the file again when it is found, and a lookup by digest.
const waitingForBytesStates = {
  UploadIntentState.needsReselect,
  ServerItemState.allocated,
  UploadIntentState.transferring,
};

/// States of an item still waiting for its bytes, or receiving them: the
/// server still holds the file as sendable. Differs from
/// [UploadIntentState.awaitingBytes] by `receiving`.
const awaitingOrReceivingBytesStates = {
  ServerItemState.allocated,
  ServerItemState.receiving,
  UploadIntentState.transferring,
};

/// The states of a file the server has taken past its bytes. A file the
/// server refused (`rejected`) or never had (`on_other_device`) is not one.
const statesPastTheirBytes = {
  ServerItemState.validating,
  ServerItemState.committing,
  ServerItemState.reviewReady,
  ServerItemState.duplicateConflict,
  ServerItemState.imported,
  ServerItemState.duplicate,
  ServerItemState.failed,
  ServerItemState.expired,
  ServerItemState.expanded,
  UploadIntentState.reviewSubmitted,
};

/// States the server changes on its own (polled). `expanded` is ended:
/// never polled, so a pruned batch cannot stall the poll.
const serverDrivenStates = {
  ServerItemState.receiving,
  ServerItemState.validating,
  ServerItemState.committing,
};

/// The server ended the item without importing it.
const failedForGoodStates = {
  ServerItemState.failed,
  ServerItemState.cancelled,
  ServerItemState.expired,
};

/// States that show a commit was acted on (a resolve-duplicate is acted
/// on only by `duplicate`). Unlike [archiveChildValidStates], `review_ready`
/// is not one of them.
const reviewAcceptedStates = {
  ServerItemState.committing,
  ServerItemState.imported,
  ServerItemState.duplicate,
  ServerItemState.duplicateConflict,
};

/// States the Uploads page counts as in progress. A file the user cancelled
/// (`cancelling`, its server not told yet) is not one of them: it counts as
/// cancelled.
const inProgressStates = {
  UploadIntentState.allocating,
  ServerItemState.allocated,
  UploadIntentState.transferring,
  ServerItemState.receiving,
  ServerItemState.validating,
  ServerItemState.committing,
  UploadIntentState.reviewSubmitted,
};

/// States the Uploads page counts as done. Unlike [reviewResolvedStates],
/// an unpacked archive (`expanded`) is one of them.
const doneStates = {
  ServerItemState.imported,
  ServerItemState.duplicate,
  ServerItemState.expanded,
};

/// The chip of the Uploads list an item is under by its state alone;
/// [UploadFilter.all] = under All only.
const uploadFilterOfState = {
  UploadIntentState.transferring: UploadFilter.uploading,
  ServerItemState.receiving: UploadFilter.uploading,
  ServerItemState.validating: UploadFilter.uploading,
  UploadIntentState.reviewSubmitted: UploadFilter.uploading,
  ServerItemState.committing: UploadFilter.uploading,
  UploadIntentState.allocating: UploadFilter.waiting,
  ServerItemState.allocated: UploadFilter.waiting,
  UploadIntentState.onOtherDevice: UploadFilter.waiting,
  ServerItemState.reviewReady: UploadFilter.toReview,
  ServerItemState.duplicateConflict: UploadFilter.toReview,
  ServerItemState.failed: UploadFilter.failed,
  UploadIntentState.rejected: UploadFilter.failed,
  UploadIntentState.sourceChanged: UploadFilter.failed,
  UploadIntentState.needsReselect: UploadFilter.failed,
  ServerItemState.imported: UploadFilter.done,
  ServerItemState.duplicate: UploadFilter.done,
  ServerItemState.expanded: UploadFilter.done,
  UploadIntentState.cancelling: UploadFilter.all,
  ServerItemState.cancelled: UploadFilter.all,
  ServerItemState.expired: UploadFilter.all,
};

/// States in which an Uploads row offers Cancel.
const cancellableStates = {
  UploadIntentState.allocating,
  ServerItemState.allocated,
  UploadIntentState.transferring,
  ServerItemState.receiving,
  ServerItemState.validating,
  ServerItemState.reviewReady,
  ServerItemState.failed,
  ServerItemState.duplicateConflict,
  UploadIntentState.sourceChanged,
  UploadIntentState.needsReselect,
  UploadIntentState.rejected,
  UploadIntentState.onOtherDevice,
};

/// States in which a file of an unpacked ZIP counts as valid. Unlike
/// [reviewAcceptedStates], `review_ready` is one of them.
const archiveChildValidStates = {
  ServerItemState.reviewReady,
  ServerItemState.committing,
  ServerItemState.imported,
  ServerItemState.duplicate,
  ServerItemState.duplicateConflict,
};

/// States of a review item whose answer is on its way.
const reviewInFlightStates = {
  UploadIntentState.reviewSubmitted,
  ServerItemState.committing,
};

/// States of a review item that is done. Unlike [doneStates], `expanded` is
/// not one of them.
const reviewResolvedStates = {
  ServerItemState.imported,
  ServerItemState.duplicate,
};

/// Ends without the bytes arriving.
const noArrivalStates = {
  ServerItemState.cancelled,
  UploadIntentState.cancelling,
  ServerItemState.expired,
};

/// States of a row whose bytes on this device were not all sent yet. Unlike
/// [pendingStates], it holds `receiving`, `needs_reselect` and
/// `source_changed`, and not `cancelling`.
const unsentStates = {
  UploadIntentState.allocating,
  ServerItemState.allocated,
  ServerItemState.receiving,
  UploadIntentState.transferring,
  UploadIntentState.needsReselect,
  UploadIntentState.sourceChanged,
};

/// States the uploads diagnostics row counts as pending. Unlike
/// [unsentStates], it holds `cancelling`, and not `receiving`,
/// `needs_reselect` or `source_changed`.
const pendingStates = {
  UploadIntentState.allocating,
  ServerItemState.allocated,
  UploadIntentState.transferring,
  UploadIntentState.cancelling,
};

/// Files held back until the user acts (the diagnostics row's quarantined
/// count).
const quarantinedStates = {
  UploadIntentState.needsReselect,
  UploadIntentState.sourceChanged,
  UploadIntentState.rejected,
};

/// Whether an item in [state] reads as sent by another device: an adopted
/// row ([bytesHere] false) the server is receiving, or one still waiting
/// while this device sees its upload's files arrive lately ([batchSending],
/// from UploadArrivals). Without network ([online] false) nothing is known
/// to move: the row reads as its stored state (Paused). One rule for the
/// Uploads page and the review.
bool sentFromOtherDevice(
  String state, {
  required bool bytesHere,
  required bool online,
  required bool batchSending,
}) =>
    online &&
    !bytesHere &&
    (state == ServerItemState.receiving ||
        (otherDeviceWaitingStates.contains(state) && batchSending));

/// Failed, refused, or waiting for the user.
const uploadAttentionStates = {
  ServerItemState.failed,
  UploadIntentState.rejected,
  UploadIntentState.needsReselect,
  UploadIntentState.sourceChanged,
  ServerItemState.duplicateConflict,
  UploadIntentState.onOtherDevice,
};

/// The codes of the storage refusals: the user's limit and the server's disk.
const storageCodes = {
  'storage_limit_exceeded',
  'insufficient_storage',
  'free_space_unknown',
};

/// The fallback for a `failed` item the server retries, used only while the
/// server's own per-item `retryable` flag is unknown.
const serverRetryableCodes = {
  'probe_timeout',
  'probe_unavailable',
  'upload_source_missing',
  'upload_validation_failed',
  'insufficient_storage',
  'free_space_unknown',
  'upload_write_failed',
};

/// The error codes of a `review_ready` item the server will refuse again, so
/// the user cannot fix it by confirming: it is shown as not
/// importable, needs attention, and cannot be reviewed.
const serverRefusedReviewCodes = {'upload_library_changed'};

bool isServerRefusedReview(String state, String? errorCode) =>
    state == ServerItemState.reviewReady &&
    serverRefusedReviewCodes.contains(errorCode);

/// Whether an item in [state] can be reviewed: ready and not refused, or a
/// duplicate conflict. One rule for Uploads rows, ZIP children and counts.
bool offersReview(String state, String? errorCode) =>
    reviewableStates.contains(state) &&
    !isServerRefusedReview(state, errorCode);

/// Whether an item in [state] is failed, refused, or waiting for the user.
/// One rule for Uploads rows, ZIP children and counts.
bool needsUserAttention(String state, String? errorCode) =>
    uploadAttentionStates.contains(state) ||
    isServerRefusedReview(state, errorCode);

/// Whether a row offers Upload anyway: the library already had its file, and
/// the file was picked on this device ([bytesHere], from
/// `UploadIntentRecord.bytesOnThisDevice`), so a stored digest tells it from
/// any other file.
bool offersUploadAnyway(String state, {required bool bytesHere}) =>
    state == ServerItemState.duplicate && bytesHere;

/// Whether a row offers to show its file in its folder: it is under the Failed
/// chip, this device knows the file's [sourcePath] and it has a file manager.
/// [waitsForFolder]: the row's run waits for its folder.
bool offersShowFile(
  String state,
  String? errorCode, {
  required String? sourcePath,
  required bool hasFileManager,
  required bool waitsForFolder,
}) {
  if (!hasFileManager || sourcePath == null || sourcePath.isEmpty) return false;
  if (waitsForFolder && needsBytesHereStates.contains(state)) return false;
  return uploadFilterOfState[state] == UploadFilter.failed ||
      isServerRefusedReview(state, errorCode);
}
