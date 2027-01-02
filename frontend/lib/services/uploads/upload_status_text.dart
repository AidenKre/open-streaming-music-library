// The words a user reads for an upload item: the one
// place an item's state and error code become text, so the Uploads page, the
// review flow and the duplicate banners say the same thing. Plain words: no
// error codes, paths or IDs, written here from the codes. The one exception
// is a final refusal the server words itself (a 503 with `retryable` false):
// [reviewActionFailedText] shows its sentence as the server sends it. Model
// code: nothing from ui/.
import 'package:frontend/api/api_client.dart'
    show ApiException, NetworkException;
import 'package:frontend/api/authenticated_client.dart'
    show TokenWithheldException;
import 'package:frontend/api/gated_send.dart' show BindingNotVerified;
import 'package:frontend/models/byte_text.dart' show formatBytesBriefly;
import 'package:frontend/models/count_text.dart' show countText, formatCount;
import 'package:frontend/models/dto/upload_dtos.dart'
    show UploadHoldReason, UploadTally;
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/library_permission_text.dart'
    show
        libraryFolderUnusableCode,
        libraryPermissionDeniedCode,
        libraryPermissionText;
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/operations/submission_failure_rules.dart'
    show valuesRefusedCode;
import 'package:frontend/services/uploads/upload_folder_walk.dart'
    show archivesNotIncludedText;
import 'package:frontend/services/uploads/upload_intent_store.dart'
    show archiveChildrenHeldCode;
import 'package:frontend/services/uploads/upload_item_rules.dart'
    show UploadRunState;
import 'package:frontend/services/uploads/upload_types.dart'
    show LeftOutReason, ReselectOutcome, RetryOutcome, batchForgottenCode;
import 'package:frontend/services/uploads/uploads_overview.dart'
    show UploadRunSummary;

/// A failed archive some of whose files the server still holds.
const archiveChildrenHeldText =
    'Some files from this archive are still held on the server. Cancel the '
    'archive, then add it again.';

/// What to tell the user about a retry's [outcome]; null when it was
/// accepted (nothing to say).
String? retryOutcomeText(RetryOutcome outcome) => switch (outcome) {
  RetryOutcome.accepted => null,
  RetryOutcome.notRetryable => "This file can't be retried.",
  RetryOutcome.archiveChildrenHeld => archiveChildrenHeldText,
  RetryOutcome.changed =>
    'This file changed on the server. Check its status and try again.',
};

/// The catch-all after an upload action failed for a reason the app cannot
/// name.
const uploadActionFailedText = 'Something went wrong. Try again.';

/// The text for a review action the server refused with [code], or null
/// when [code] is none the review page names (the detail line's fallback is
/// not part of it). `upload_library_changed` is an item's state, never a
/// refusal answer, so it has none.
String? reviewRefusalText(String? code) => switch (code) {
  'upload_review_version_conflict' =>
    'This file changed on the server since you opened it. Check it and '
        'confirm again.',
  'tag_write_unsupported' =>
    "This file type can't take written tags. Import without writing "
        'tags.',
  'tag_write_failed' =>
    "The tags couldn't be written to the file. Try again, or import "
        'without writing tags.',
  'insufficient_storage' =>
    "The server doesn't have enough free space to import this file "
        'right now.',
  'free_space_unknown' =>
    "The server can't check its free space right now, so this file was "
        'not imported.',
  'probe_timeout' || 'probe_unavailable' =>
    "The server couldn't check this file right now. Try again.",
  'upload_item_not_committable' =>
    "This file can't be imported in its current state.",
  'operation_conflict' =>
    'This import was already sent with other choices. Check the file '
        'and confirm again.',
  'upload_item_not_resolvable' =>
    "This file can't be marked as already in your library now.",
  'upload_duplicate_match_unavailable' =>
    'That library track is no longer available.',
  'upload_prepared_unreadable' =>
    "The server couldn't read the file after preparing it.",
  libraryPermissionDeniedCode => libraryPermissionText,
  // The tags are the only values of a review answer that a person types.
  valuesRefusedCode =>
    "The server didn't accept these tags. A text can have at most 1,000 "
        'characters, and a number can be at most 2,147,483,647.',
  _ => null,
};

/// What a failed review action tells the user, by its cause: no connection,
/// a busy server (503 only: a full disk is not "busy"), a refusal the page
/// has words for, else the catch-all.
String reviewActionFailedText(Object error) => switch (error) {
  NetworkException() ||
  TokenWithheldException() ||
  BindingNotVerified() => "Can't reach your server right now.",
  ApiException(statusCode: 503, :final finalRefusalMessage?) =>
    finalRefusalMessage,
  ApiException(statusCode: 503) => 'The server is busy. Try again in a moment.',
  ApiException(:final errorCode) =>
    reviewRefusalText(errorCode) ?? uploadActionFailedText,
  _ => uploadActionFailedText,
};

/// A review action on an item this device holds no upload record of: the
/// app sent nothing.
const reviewItemNotHereText =
    "This file isn't in this device's list of uploads, so nothing was sent.";

/// An unpacked archive whose file list the server no longer keeps (its
/// retention ended); nothing can bring the list back. Hedged: none of its
/// files may have been imported, or an imported one deleted since.
const archiveFileListGoneText =
    'The server no longer keeps the list of files from this archive. Check '
    'your library for the files it imported.';

/// The row of a file refused for the user's storage limit, at allocation or
/// at its content request. The numbers are on the usage line.
const storageLimitFileText =
    "This upload would take your library past its storage limit. Delete "
    "tracks or ask the server's admin to raise it.";

/// The same refusal for a ZIP, whose unpack was refused.
const storageLimitArchiveText =
    "This archive would take your library past its storage limit. Nothing "
    "was unpacked. Delete tracks or ask the server's admin to raise the "
    "limit.";

/// What a picked file says that the server had already, so it was never sent.
const ({String status, String? detail}) skippedUnsentTexts = (
  status: 'Already on the server',
  detail: 'not uploaded again',
);

/// The size of a file, or how much of it is [sent]; null while neither is
/// known.
String? uploadSizeText({int? sent, int? total}) => switch ((sent, total)) {
  (final s?, final t?) =>
    '${formatBytesBriefly(s)} of ${formatBytesBriefly(t)}',
  (final s?, null) => '${formatBytesBriefly(s)} sent',
  (null, final t?) => formatBytesBriefly(t),
  _ => null,
};

/// The status of an adopted item whose bytes another device is sending.
const otherDeviceSendingStatus = 'Uploading from another device';

/// Its explanation.
const otherDeviceSendingText = 'Another device is sending this upload.';

/// A file of an unpacked archive whose received copy the server lost: the
/// server does not retry such a file, and the archive's file list offers no
/// Retry or Cancel, so the one step that works is adding the archive again.
const archiveFileSourceMissingText =
    'The server no longer has this file from the archive. Add the archive '
    'again to upload it.';

/// The status and detail an item in [state] shows, the same on the Uploads
/// page and in the review. [fromOtherDevice]: see `sentFromOtherDevice`;
/// [paused] and [bytesHere] as for [uploadStatusText] and
/// [uploadDetailText].
({String status, String? detail}) uploadItemTexts(
  UploadItemState state, {
  String? errorCode,
  required bool bytesHere,
  required bool paused,
  required bool fromOtherDevice,
  bool fromArchive = false,
  bool retryOffered = true,
  String? displayName,
  UploadHoldReason? holdReason,
}) => (
  // Only the row being received is uploading; a waiting one still waits.
  status: fromOtherDevice && state == UploadItemState.receiving
      ? otherDeviceSendingStatus
      : uploadStatusText(
          state,
          errorCode: errorCode,
          paused: paused,
          holdReason: holdReason,
        ),
  detail: fromOtherDevice
      ? otherDeviceSendingText
      : uploadDetailText(
          state,
          errorCode: errorCode,
          bytesHere: bytesHere,
          fromArchive: fromArchive,
          retryOffered: retryOffered,
          displayName: displayName,
        ),
);

/// The line for a held `review_ready` item: its [reason], or the plain
/// "Ready for review" when there is none (or the app did not know it).
String holdReasonText(UploadHoldReason? reason) => switch (reason) {
  UploadHoldReason.needsTags => 'Missing a title or an artist',
  UploadHoldReason.checkIncomplete => 'Could not be imported automatically',
  UploadHoldReason.importFailed => 'Import failed',
  UploadHoldReason.sameAudioOtherTags =>
    'Same audio as a track in your library, with other tags',
  null => 'Ready for review',
};

/// The short status of an item in [state], given its last [errorCode].
/// [paused]: network work is off, so a transfer isn't moving.
/// [holdReason]: why the server holds a `review_ready` item, when known.
String uploadStatusText(
  UploadItemState state, {
  String? errorCode,
  bool paused = false,
  UploadHoldReason? holdReason,
}) => switch ((state, errorCode)) {
  (
    UploadItemState.allocated,
    'upload_slots_busy' || 'upload_write_failed' || 'free_space_unknown',
  ) =>
    'Waiting for the server',
  (UploadItemState.allocated, 'insufficient_storage') => 'Waiting for space',
  (UploadItemState.allocating || UploadItemState.allocated, _) => 'Waiting',
  (UploadItemState.transferring || UploadItemState.receiving, _) =>
    paused ? 'Paused' : 'Uploading',
  (UploadItemState.validating, _) => 'Checking',
  (UploadItemState.reviewSubmitted, _) => 'Sending',
  (UploadItemState.reviewReady, 'upload_library_changed') =>
    "Can't be imported",
  (UploadItemState.reviewReady, _) => holdReasonText(holdReason),
  (UploadItemState.committing, _) => 'Importing',
  (UploadItemState.imported, _) => 'Imported',
  (UploadItemState.duplicate, _) => 'Already in your library',
  (UploadItemState.expanded, _) => 'Archive unpacked',
  (UploadItemState.failed, _) => 'Failed',
  (UploadItemState.duplicateConflict, _) => 'Needs a decision',
  (UploadItemState.expired, _) => 'Expired',
  (UploadItemState.cancelled, _) => 'Cancelled',
  (UploadItemState.cancelling, _) => 'Cancelling',
  (UploadItemState.sourceChanged, _) => 'File changed',
  (UploadItemState.needsReselect, _) => 'Reselect file to retry',
  (UploadItemState.rejected, _) => 'Not accepted',
  (UploadItemState.onOtherDevice, _) => 'Waiting for the file',
  (UploadItemState.unknown, _) => 'Unknown status',
};

/// A longer explanation for an item in [state], or null when the status
/// says it all. [bytesHere]: this device holds the file's bytes (it was
/// picked here); false for an adopted row. [fromArchive]: a file of an
/// unpacked archive (a ZIP child). [displayName]: a refusal for the storage
/// limit reads the archive's sentence for a name ending in `.zip`, whatever
/// the case, and the file's sentence otherwise. [retryOffered]: the screen
/// offers a Retry for this item; false drops "Try again" from the sentences
/// that end with it.
String? uploadDetailText(
  UploadItemState state, {
  String? errorCode,
  bool bytesHere = true,
  bool fromArchive = false,
  bool retryOffered = true,
  String? displayName,
}) => switch (state) {
  UploadItemState.allocated => switch (errorCode) {
    'upload_slots_busy' =>
      'The server is busy with other uploads. This one will start soon.',
    'insufficient_storage' =>
      "The server doesn't have enough free space right now. This file "
          'will be sent when space is free.',
    'free_space_unknown' =>
      "The server can't check its free space right now. This file will "
          'be sent when it can.',
    'upload_write_failed' =>
      "The server couldn't store the file. It will be sent again.",
    'upload_interrupted' ||
    'upload_idle_timeout' ||
    'upload_incomplete' => 'The upload was interrupted. It will start again.',
    _ => null,
  },
  // Only a device that holds the bytes sends it. Shown only while no
  // other device is seen sending the upload (otherDeviceSendingText
  // then); also reached on the device that added it, after it lost its
  // record (a sign-out and sign-in, a reset), so name no device.
  UploadItemState.onOtherDevice =>
    "This device cannot find this file, so it can't send it. Cancel it "
        'and add it again.',
  UploadItemState.needsReselect =>
    'This app can no longer open the file. Pick the same file again to '
        'continue.',
  UploadItemState.sourceChanged =>
    'The file changed after it was picked. Pick the original file again, '
        'or cancel it and add it again.',
  UploadItemState.failed || UploadItemState.rejected => switch (errorCode) {
    archiveChildrenHeldCode => archiveChildrenHeldText,
    'upload_too_large' => 'This file is larger than the server accepts.',
    'upload_limit_exceeded' => 'This upload is over a limit set by the server.',
    'storage_limit_exceeded' =>
      displayName != null && displayName.toLowerCase().endsWith('.zip')
          ? storageLimitArchiveText
          : storageLimitFileText,
    'upload_digest_mismatch' || 'upload_length_mismatch' =>
      'The server received different bytes than the file you picked.',
    'upload_stored_file_changed' when fromArchive =>
      'The file changed on the server after it was uploaded. Add the archive '
          'again.',
    'upload_stored_file_changed' =>
      'The file changed on the server after it was uploaded. Add it again.',
    'upload_write_failed' => 'The server could not store the file.',
    // An archive's file list offers no Retry or Cancel for a file.
    'insufficient_storage' when fromArchive || !retryOffered =>
      "The server doesn't have enough free space.",
    'insufficient_storage' =>
      "The server doesn't have enough free space. Try again later.",
    'free_space_unknown' when fromArchive || !retryOffered =>
      "The server can't check its free space right now.",
    'free_space_unknown' =>
      "The server can't check its free space right now. Try again later.",
    'upload_item_not_receivable' => 'The server no longer accepts this file.',
    'source_unavailable' => "The file couldn't be read.",
    'upload_invalid_audio' => "This file isn't readable audio.",
    'upload_unsupported_audio' =>
      "The server doesn't accept this audio format.",
    'probe_timeout' when fromArchive || !retryOffered =>
      "The server couldn't check this file in time.",
    'probe_timeout' =>
      "The server couldn't check this file in time. Try again.",
    'probe_unavailable' when fromArchive || !retryOffered =>
      "The server can't check files right now.",
    'probe_unavailable' =>
      "The server can't check files right now. Try again later.",
    'upload_validation_failed' when fromArchive || !retryOffered =>
      "The server couldn't finish checking this file.",
    'upload_validation_failed' =>
      "The server couldn't finish checking this file. Try again.",
    // Retry needs the bytes again: only a device that has them can
    // send it. The device that added it is not named: it often can't
    // retry either.
    'upload_source_missing' when fromArchive => archiveFileSourceMissingText,
    'upload_source_missing' when !bytesHere =>
      'The server no longer has the received file, and this device '
          'cannot find it. Add the file again to upload it.',
    'upload_source_missing' when !retryOffered =>
      'The server no longer has the received file.',
    'upload_source_missing' =>
      'The server no longer has the received file. Try again to send it.',
    'upload_batch_expired' =>
      'The server no longer has this upload. Add the file again.',
    libraryPermissionDeniedCode => libraryPermissionText,
    _ => _zipRefusalText(errorCode) ?? "The upload couldn't be completed.",
  },
  UploadItemState.reviewReady => _reviewReadyText(errorCode, fromArchive),
  UploadItemState.duplicateConflict =>
    'A matching track was added to your library after review.',
  UploadItemState.expired when errorCode == batchForgottenCode =>
    'The server no longer has a record of this upload. Check your '
        "library, and add the file again if it isn't there.",
  UploadItemState.expired =>
    'This file was kept too long without being imported. Add it again '
        'to upload it.',
  UploadItemState.allocating => null,
  UploadItemState.transferring => null,
  UploadItemState.receiving => null,
  UploadItemState.validating => null,
  UploadItemState.reviewSubmitted => null,
  UploadItemState.committing => null,
  UploadItemState.imported => null,
  UploadItemState.duplicate => null,
  UploadItemState.expanded => null,
  UploadItemState.cancelled => null,
  UploadItemState.cancelling => null,
  UploadItemState.unknown => null,
};

/// Why a ZIP archive was refused, or null for a code of another kind.
String? _zipRefusalText(String? errorCode) => switch (errorCode) {
  'upload_archive_unsupported' => "This server doesn't accept ZIP archives.",
  'upload_archive_invalid' => "This isn't a valid ZIP archive.",
  'upload_archive_corrupt' => 'The ZIP archive is damaged.',
  'upload_archive_unsafe_path' || 'upload_archive_unsafe_member' =>
    "The ZIP archive contains a file that isn't allowed.",
  'upload_archive_encrypted' => 'The ZIP archive is password-protected.',
  'upload_archive_unsupported_compression' =>
    "The ZIP archive uses a compression method that isn't supported.",
  'upload_archive_duplicate_names' =>
    'The ZIP archive has two files with the same name.',
  'upload_archive_nested' => 'The ZIP archive contains another archive.',
  'upload_archive_too_many_members' =>
    'The ZIP archive contains too many files.',
  'upload_archive_ratio_exceeded' => 'The ZIP archive looks unsafe to unpack.',
  _ => null,
};

/// Why a file ready for review could not be imported, or null when nothing
/// went wrong.
String? _reviewReadyText(String? errorCode, bool fromArchive) =>
    switch (errorCode) {
      null => null,
      // The refused copy stays on the server until cancelled. A file of an
      // archive has no Cancel in the archive's row or file list: the
      // archive is added again.
      'upload_library_changed' when fromArchive =>
        "This file could not be imported: the server's library folder was "
            "changed outside the server. After the server's admin fixes "
            'it, add the archive again.',
      'upload_library_changed' =>
        "This file could not be imported: the server's library folder was "
            "changed outside the server. After the server's admin fixes "
            'it, cancel this upload and add the file again.',
      libraryFolderUnusableCode =>
        "This account's music folder on the server is not usable. The "
            "server's admin needs to fix it.",
      _ =>
        reviewRefusalText(errorCode) ??
            "The import couldn't be finished. Try again.",
    };

/// Why a picked file was left out of an upload.
String leftOutReasonText(LeftOutReason reason) => switch (reason) {
  LeftOutReason.empty => 'The file is empty.',
  LeftOutReason.tooLarge => 'The file is larger than the server accepts.',
  LeftOutReason.unreadable => "The file couldn't be read.",
  LeftOutReason.changedWhileReading =>
    'The file changed while it was being read.',
  LeftOutReason.waitingOnServer => 'The server already has this file waiting.',
  LeftOutReason.failedBefore =>
    'An earlier upload of this file failed on the server.',
  LeftOutReason.sentWithEarlierUpload =>
    'This file is part of an earlier upload and is sent with it.',
};

/// A file of a run waiting for its folder, which needs its bytes.
const waitingForFolderText = 'Waiting for the folder';

/// The notice when a folder holds no audio file.
String noAudioFilesText(String folderName, {int archives = 0}) => archives == 0
    ? 'No audio files in $folderName.'
    : 'No audio files in $folderName. ${archivesNotIncludedText(archives)}';

/// The notice when a folder could not be read.
String folderUnreadableText(String folderName) =>
    "The folder $folderName couldn't be read.";

/// The last line of a notice that lists only part of the left-out files.
String moreLeftOutText(int n) =>
    n == 1 ? 'and 1 more file' : 'and ${formatCount(n)} more files';

/// How many files of [run] the storage limit kept from being uploaded; null
/// when there are none, while the number is unknown, and while the run is still
/// preparing or waits for its folder.
String? notUploadedText(UploadRunSummary run) {
  final files = run.notSentLimit ?? 0;
  if (files <= 0 ||
      run.state == UploadRunState.preparing ||
      run.state == UploadRunState.needsFolder) {
    return null;
  }
  return 'Not uploaded, over your storage limit: '
      '${countText(files, '1 file', 'files')}';
}

/// What can be done about the files that [notUploadedText] counts; null when it
/// says nothing.
String? overLimitAdviceText(UploadRunSummary run) =>
    notUploadedText(run) == null ? null : storageLimitFileText;

/// The line of a run, or null for none. "Paused" is read from the
/// connection, never stored. A run waiting for its folder counts the files
/// that still need it (the summary's `filesLeft`), whatever the connection.
/// A sending run with nothing left to do reads as a finished one
/// (`UploadRunSummary.displayState`).
String? runLine(
  UploadRunSummary run, {
  required bool connected,
  bool serverOffersUploads = true,
}) {
  final state = run.displayState;
  if (state == UploadRunState.needsFolder) {
    const ask = 'Choose the folder again to continue';
    final left = run.filesLeft;
    if (run.filesFound == null || left == null || left <= 0) return ask;
    return left == 1
        ? '$ask (1 file left)'
        : '$ask (${formatCount(left)} files left)';
  }
  final notUploaded = notUploadedText(run);
  if (notUploaded != null) return notUploaded;
  final active =
      state == UploadRunState.preparing || state == UploadRunState.sending;
  if (!active) return null;
  if (!connected) {
    // A server that answered and offers no uploads is reachable: the banner
    // names the cause, so the line does not claim a lost connection.
    return serverOffersUploads
        ? 'Paused: not connected to the server'
        : 'Paused';
  }
  if (state != UploadRunState.preparing) return null;
  if (run.waitingForServer) return 'Waiting for the server to answer';
  final found = run.filesFound;
  if (found == null) return null;
  // A recount starts from the stored count: never more than found.
  final prepared = (run.filesPrepared ?? 0).clamp(0, found);
  return 'Preparing ${formatCount(prepared)} of ${formatCount(found)}';
}

/// What to tell the user after a reselect, or null for nothing.
String? reselectOutcomeText(ReselectOutcome outcome) => switch (outcome) {
  ReselectOutcome.accepted || ReselectOutcome.notNeeded => null,
  ReselectOutcome.differentFile =>
    "That's a different file. Pick the same file that was added.",
  ReselectOutcome.unreadable => "That file couldn't be read.",
  ReselectOutcome.changedWhileReading =>
    'The file changed while it was being read. Try again.',
};

/// The notice after Try again: how many failed imports were sent again, and
/// how many were kept for review because they hold edits.
String retryFailedImportsText(int sent, {int kept = 0}) {
  final sentText = switch (sent) {
    0 => 'No failed import could be sent again.',
    1 => '1 file was sent to be imported again.',
    _ => '${formatCount(sent)} files were sent to be imported again.',
  };
  if (kept == 0) return sentText;
  final keptText = kept == 1
      ? '1 file you started editing was kept for review.'
      : '${formatCount(kept)} files you started editing were kept for '
            'review.';
  return '$sentText $keptText';
}

/// The line over one tally: "{n} files", then the groups that are above 0,
/// joined with " · ", and the run's files left out. A null [total] (the run
/// has not counted its files yet) leaves "{n} files" out, so the line starts
/// with its first group; null when nothing is left to show. [needAttention]
/// counts the run's files that wait on the person (see
/// `UploadRunSummary.tallyOf`).
String? tallyText({
  required int? total,
  required UploadTally tally,
  int leftOut = 0,
  int needAttention = 0,
}) {
  return joinKnownFacts([
    if (total != null) countText(total, '1 file', 'files'),
    if (tally.imported > 0) '${formatCount(tally.imported)} imported',
    if (tally.skipped > 0)
      '${formatCount(tally.skipped)} skipped (already in your library)',
    if (tally.needReview > 0)
      '${formatCount(tally.needReview)} '
          '${tally.needReview == 1 ? 'needs' : 'need'} review',
    if (tally.failed > 0) '${formatCount(tally.failed)} failed',
    if (needAttention > 0)
      '${formatCount(needAttention)} '
          '${needAttention == 1 ? 'needs' : 'need'} attention',
    if (tally.waitingToCheck > 0)
      '${formatCount(tally.waitingToCheck)} waiting to be checked',
    if (tally.queued > 0) '${formatCount(tally.queued)} queued',
    if (tally.uploading > 0) '${formatCount(tally.uploading)} uploading',
    if (tally.importing > 0) '${formatCount(tally.importing)} importing',
    if (tally.cancelled > 0) '${formatCount(tally.cancelled)} cancelled',
    if (tally.expired > 0) '${formatCount(tally.expired)} expired',
    if (leftOut > 0) '${formatCount(leftOut)} left out',
  ]);
}
