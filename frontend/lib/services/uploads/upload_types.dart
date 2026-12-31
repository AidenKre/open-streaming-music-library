// The values the upload manager answers with (why files were left out, what
// a reselect or retry came to, the unavailable error) and the upload error
// codes it decides by. Pure model types: no I/O, nothing from ui/.
import 'package:frontend/api/api_client.dart' show ApiException;
import 'package:frontend/models/library_permission_text.dart'
    show libraryPermissionDeniedCode;

/// The server no longer knows an upload batch.
const batchForgottenCode = 'upload_batch_not_found';

/// The server refused to retry an archive while files of it are still held.
const archiveChildrenHeldCode = 'upload_archive_children_held';

/// The server refused to retry a failed file.
const retryRefusedCode = 'upload_item_not_retryable';

/// The refusals of a Retry that a row keeps.
const retryRefusalCodes = [archiveChildrenHeldCode, retryRefusedCode];

/// The refusal of a content request that leaves a file `failed` because the
/// owner's limit is reached; its row is one of the run's not-sent files.
const storageLimitExceededCode = 'storage_limit_exceeded';

/// The refusal of a file larger than its allocation.
const uploadTooLargeCode = 'upload_too_large';

/// The refusals the app ends a file with and cancels on the server itself.
const appCancelledCodes = [
  storageLimitExceededCode,
  uploadTooLargeCode,
  libraryPermissionDeniedCode,
];

/// The server no longer knows an upload item.
const itemForgottenCode = 'upload_item_not_found';

/// The server's codes for an upload it no longer has: the one file, or its
/// batch.
const forgottenUploadCodes = {itemForgottenCode, batchForgottenCode};

/// Whether [error] says the server forgot the upload batch: it kept the
/// record for its retention time, then removed it.
bool isBatchForgotten(Object error) =>
    error is ApiException &&
    error.statusCode == 404 &&
    error.errorCode == batchForgottenCode;

/// Uploads can't be added: the server doesn't advertise them, or the
/// session's binding is gone.
class UploadsUnavailable implements Exception {
  const UploadsUnavailable();
}

/// A review action names an item this device holds no upload record of:
/// nothing was frozen or sent.
class UploadIntentMissing implements Exception {
  const UploadIntentMissing();
}

/// Why a selected file was left out of the upload.
enum LeftOutReason {
  empty,
  tooLarge,
  unreadable,
  changedWhileReading,

  /// The server answered `waiting` for its digest and length.
  waitingOnServer,

  /// The server answered `failed_before` for its digest and length.
  failedBefore,

  /// The file took over the waiting row of an earlier upload and is sent
  /// through it.
  sentWithEarlierUpload,
}

class LeftOutFile {
  const LeftOutFile(this.displayName, this.reason);
  final String displayName;
  final LeftOutReason reason;
}

/// What `UploadManager.reselect` or `UploadManager.uploadAnyway` did.
enum ReselectOutcome {
  accepted,
  differentFile,
  unreadable,
  changedWhileReading,
  notNeeded,
}

class AddFilesResult {
  const AddFilesResult({required this.batchUuids, required this.leftOut});
  final List<String> batchUuids;
  final List<LeftOutFile> leftOut;
}

/// What `UploadManager.retry` came to.
enum RetryOutcome {
  /// The server took the retry; the item moved on.
  accepted,

  /// The item is not in a state the server retries; its real state is stored.
  notRetryable,

  /// A failed archive some of whose files the server still holds: retrying
  /// cannot help; the archive is cancelled and added again.
  archiveChildrenHeld,

  /// The item changed since it was read (review version); its real state is
  /// stored.
  changed,
}
