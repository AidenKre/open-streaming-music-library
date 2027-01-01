// The upload runs' states and the shared rules over an item's state: the
// attention and review predicates. Pure model code: no I/O, nothing from ui/.
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/models/upload_item_state.dart';

/// The states of an upload run (`upload_runs.state`), exactly the schema's
/// list.
abstract final class UploadRunState {
  static const preparing = 'preparing';
  static const needsFolder = 'needs_folder';
  static const sending = 'sending';
  static const stoppedAtLimit = 'stopped_at_limit';
  static const done = 'done';
  static const cancelled = 'cancelled';

  /// The states of a run whose prepared files are being sent.
  static const sendingFiles = {sending, stoppedAtLimit};

  /// The states of a run that can be cancelled.
  static const cancellable = {preparing, needsFolder, sending, stoppedAtLimit};
}

/// The kinds of an upload run (`upload_runs.kind`), exactly the schema's list.
abstract final class UploadRunKind {
  static const files = 'files';
  static const folder = 'folder';
}

/// The label of a run of the picked files [names]: that of the one file there
/// is, else 'Selected files'. A folder's run has the folder's name.
String filesRunLabel(Iterable<String> names) =>
    names.length == 1 ? names.single : 'Selected files';

/// Whether an item in [state] reads as sent by another device: an adopted
/// row ([bytesHere] false) the server is receiving, or one still waiting
/// while this device sees its upload's files arrive lately ([batchSending],
/// from UploadArrivals). Without network ([online] false) nothing is known
/// to move: the row reads as its stored state (Paused). One rule for the
/// Uploads page and the review.
bool sentFromOtherDevice(
  UploadItemState state, {
  required bool bytesHere,
  required bool online,
  required bool batchSending,
}) =>
    online &&
    !bytesHere &&
    (state == UploadItemState.receiving ||
        (UploadStateGroup.otherDeviceWaiting.contains(state) && batchSending));

/// The states of the rows that every read of the server's files moves on.
final followedUploadStates = {
  ...UploadStateGroup.reviewable.states,
  UploadItemState.onOtherDevice,
  UploadItemState.failed,
};

/// [followedUploadStates] and unpacked archives: the rows that a read for a
/// page moves on. The status poll never reads an unpacked archive.
final pageReadUploadStates = {
  ...followedUploadStates,
  UploadItemState.expanded,
};

/// Whether a row in the state [was] may take the server's state [now]. Only
/// with [sendsAgain] does a row the server works on go back to waiting for its
/// bytes. In its own state a row takes a newer reason or Retry flag, but not
/// in review, where the reason is that of a refused answer.
bool takesServerState(
  UploadItemState was,
  UploadItemState now, {
  required bool sendsAgain,
}) {
  if (was == UploadItemState.expanded) {
    return UploadStateGroup.ended.contains(now);
  }
  final withServer = UploadStateGroup.serverDriven.contains(was);
  if (!withServer && !followedUploadStates.contains(was)) return false;
  if (UploadStateGroup.awaitingOrReceivingBytes.contains(now)) {
    return withServer && sendsAgain;
  }
  return was != now || !UploadStateGroup.reviewable.contains(was);
}

/// The codes of the storage refusals: the user's limit and the server's disk.
const storageCodes = {
  'storage_limit_exceeded',
  'insufficient_storage',
  'free_space_unknown',
};

/// The error codes of a `review_ready` item the server will refuse again, so
/// the user cannot fix it by confirming: it is shown as not
/// importable, needs attention, and cannot be reviewed.
const serverRefusedReviewCodes = {'upload_library_changed'};

bool isServerRefusedReview(UploadItemState state, String? errorCode) =>
    state == UploadItemState.reviewReady &&
    serverRefusedReviewCodes.contains(errorCode);

/// Whether an item in [state] can be reviewed: ready and not refused, or a
/// duplicate conflict. One rule for Uploads rows, ZIP children and counts.
bool offersReview(UploadItemState state, String? errorCode) =>
    UploadStateGroup.reviewable.contains(state) &&
    !isServerRefusedReview(state, errorCode);

/// Whether an item in [state] is failed, refused, or waiting for the user.
/// One rule for Uploads rows, ZIP children and counts.
bool needsUserAttention(UploadItemState state, String? errorCode) =>
    UploadStateGroup.attention.contains(state) ||
    isServerRefusedReview(state, errorCode);

/// Whether a row offers Retry. [retryable]: the server's flag; null when
/// unknown, which offers none.
bool offersServerRetry(
  UploadItemState state,
  String? errorCode, {
  required bool? retryable,
  required bool bytesHere,
}) =>
    state == UploadItemState.failed &&
    retryable == true &&
    // The server's Retry of a lost received file waits for the bytes again,
    // which this device can't send without them.
    (errorCode != 'upload_source_missing' || bytesHere);

/// Whether the file was left unsent because the library had it when it was
/// picked, as `UploadIntentStore.skippedUnsentCounts` counts them.
bool wasSkippedUnsent(
  UploadItemState state, {
  required String? transferOperationUuid,
  required String? runId,
}) =>
    state == UploadItemState.duplicate &&
    transferOperationUuid == null &&
    runId != null;

/// Whether a row offers Upload anyway: the library already had its file, and
/// the file was picked on this device ([bytesHere], from
/// `UploadIntentRecord.bytesOnThisDevice`), so a stored digest tells it from
/// any other file.
bool offersUploadAnyway(UploadItemState state, {required bool bytesHere}) =>
    state == UploadItemState.duplicate && bytesHere;

/// Whether a row offers to show its file in its folder: it is under the Failed
/// chip, this device knows the file's [sourcePath] and it has a file manager.
/// [waitsForFolder]: the row's run waits for its folder.
bool offersShowFile(
  UploadItemState state,
  String? errorCode, {
  required String? sourcePath,
  required bool hasFileManager,
  required bool waitsForFolder,
}) {
  if (!hasFileManager || sourcePath == null || sourcePath.isEmpty) return false;
  if (waitsForFolder && UploadStateGroup.needsBytesHere.contains(state)) {
    return false;
  }
  return state.chip == UploadFilter.failed ||
      isServerRefusedReview(state, errorCode);
}
