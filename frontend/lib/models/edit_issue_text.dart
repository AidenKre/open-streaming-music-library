import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/edit_issue.dart';

/// The name of the list of all edits that need the person.
const editIssuesName = 'Edits to review';

const nothingToReviewMessage = 'Nothing to review';

const editIssuesFailedMessage = "Couldn't load your edits.";

/// The name of the sheet that asks [question].
String editQuestionName(EditQuestion question) => throw UnimplementedError();

/// What the person is asked about [question].
String editQuestionText(EditQuestion question) => throw UnimplementedError();

/// What a list of edits says of [issue]. Its changed tracks follow.
String editIssueMessage(EditIssue issue) => throw UnimplementedError();

/// '2 of 11 tracks changed on the server since you edited them:'; null where no
/// changed track is known by name.
String? changedTracksText(EditConflict conflict) => throw UnimplementedError();

/// What the merge does that gives the artist [oldName] the name of another one.
String artistMergeText(String oldName, ArtistMergePreview merge) =>
    throw UnimplementedError();

/// '“Live” becomes “Live (Quintet)”.'
String renamedAlbumText(RenamedAlbum album) => throw UnimplementedError();

const renamedAlbumsText =
    'Albums that both have are kept, not combined. These get another name:';

const mergeCannotBeUndoneText = "A merge can't be undone.";
