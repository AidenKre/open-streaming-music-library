import 'package:frontend/models/count_text.dart';

/// The words of the box an upload's Cancel opens before it acts.
const cancelRunTitle = 'Cancel this upload?';
const cancelRunKeepLabel = 'Keep uploading';
const cancelRunConfirmLabel = 'Cancel upload';
const cancelRunCloseLabel = 'Close';
const cancelRunNothingLeftText =
    'No file of this upload is queued or uploading. '
    'Nothing is left to cancel.';
const cancelRunUnknownText =
    'Files that are queued or still uploading are cancelled. '
    'Files that already finished uploading are kept.';

/// The box's sentence for [toCancel] files to be cancelled and [kept] files
/// kept. Either unknown (null): the sentence without numbers, never a 0. A
/// part whose number is 0 is left out.
String cancelRunBoxText({required int? toCancel, required int? kept}) {
  if (toCancel == null || kept == null) return cancelRunUnknownText;
  if (toCancel == 0) return cancelRunNothingLeftText;
  return [
    if (toCancel > 0)
      toCancel == 1
          ? '1 file that is queued or uploading will be cancelled.'
          : '${formatCount(toCancel)} files that are queued or uploading '
                'will be cancelled.',
    if (kept > 0)
      kept == 1 ? '1 file is kept.' : '${formatCount(kept)} files are kept.',
  ].join(' ');
}
