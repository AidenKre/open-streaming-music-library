// What the review of an upload says of itself. The texts of a file's state and
// of a failed action are in upload_status_text.dart.
import 'package:frontend/models/count_text.dart';
import 'package:frontend/services/library_tools_pages.dart'
    show LibraryToolsUnreachable;

/// The place of a file in the review; the first [position] is 0.
String reviewPositionText(int position, int total) =>
    'File ${formatCount(position + 1)} of ${formatCount(total)}';

const nothingToReviewText = 'Nothing to review right now.';

/// The edits that this device keeps of the file on screen could not be read.
const editsNotLoadedText =
    "Couldn't load your edits of this file. It is shown with its own tags.";

/// The review was opened at a file that is not in it.
const startFileGoneText = 'That file is no longer waiting for review.';

/// What the review page says when its load failed for [reason]; without a
/// reason, the server's own [refusal] sentence when it gave one.
String reviewLoadFailedText(
  LibraryToolsUnreachable? reason, {
  String? refusal,
}) => switch (reason) {
  LibraryToolsUnreachable.needsConnection =>
    'The files to review need a connection.',
  LibraryToolsUnreachable.differentServer =>
    'The files to review are not available: a different server answers '
        'at this address.',
  LibraryToolsUnreachable.signedOut =>
    'The files to review are not available: you are signed out.',
  null => refusal ?? "Couldn't load the files to review.",
};

/// The import was asked for a file, or a version of it, that is not the one on
/// screen any more.
const reviewedFileChangedText =
    'This file changed while you were choosing. Check it and import again.';

const alreadyImportingText = 'This file is already being imported.';

/// An import that was not sent because of [offText], the reason why the
/// server's actions are off.
String notImportedText(String offText) =>
    '${offText.endsWith('.') ? offText : '$offText.'} Nothing was imported.';

/// What came of a file: [isInLibrary] when it was closed as a duplicate of a
/// track, and nothing was imported.
String reviewOutcomeText(String filename, {required bool isInLibrary}) =>
    isInLibrary
    ? '“$filename” is already in your library'
    : '“$filename” was imported';

/// The line below the switch that writes the tags into the imported file.
/// [isSupported] is null while it is not known whether the file takes them.
String tagWritingText({required bool? isSupported}) => switch (isSupported) {
  true => 'Your original file is never changed.',
  false => "This file type can't take written tags.",
  null =>
    "It isn't known yet whether this file can take written tags. The server "
        'checks when you import.',
};

/// The line under the title of the review: 'File 1 of 3 ready for review'.
String reviewHeadText(String positionText, String statusText) =>
    '$positionText ${statusText.substring(0, 1).toLowerCase()}'
    '${statusText.substring(1)}';
