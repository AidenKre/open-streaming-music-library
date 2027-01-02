import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/media_kind.dart';

/// The name of the list of all edits that need the person.
const editIssuesName = 'Edits to review';

const nothingToReviewMessage = 'Nothing to review';

const editIssuesFailedMessage = "Couldn't load your edits.";

const mergeQuestionTitle = 'Merge two artists?';

/// The name of the sheet that asks [question]. [mergesNothing]: no other artist
/// has the new name of a rename any more.
String editQuestionName(EditQuestion question, {required bool mergesNothing}) =>
    switch (question) {
      EditConflict() => 'Edit conflict',
      MergeQuestion() when mergesNothing => 'Rename this artist?',
      MergeQuestion() => mergeQuestionTitle,
    };

/// What the person is asked about [question].
String editQuestionText(EditQuestion question) => switch (question) {
  EditConflict(:final name) =>
    '“$name” changed on the server since you edited it. Keep your changes '
        '(re-apply them on top of the server version), or discard them and '
        'take the server version?',
  MergeQuestion(:final question) => question,
};

/// What a list of edits says of [issue]. Its changed tracks follow.
String editIssueMessage(EditIssue issue) => switch (issue) {
  EditConflict() =>
    changedTracksText(issue) ?? 'Changed on the server since you edited it.',
  MergeQuestion(:final question) => question,
  RejectedEdit(:final reason) => reason,
  UnsavedEdit(:final sentence) => sentence,
};

/// '2 of 11 tracks changed on the server since you edited them:'; null where no
/// changed track is known by name.
String? changedTracksText(EditConflict conflict) {
  final EditConflict(:changedCount, :trackCount) = conflict;
  if (changedCount == 0 || trackCount == null) return null;
  return '${formatCount(changedCount)} of '
      '${MediaKind.tracks.countLine(trackCount)} changed on the server since '
      'you edited ${trackCount == 1 ? 'it' : 'them'}:';
}

/// The changed tracks that are named, and how many more there are.
List<String> changedTrackLines(EditConflict conflict) {
  final EditConflict(:changedCount, :changedTracks) = conflict;
  final more = changedCount - changedTracks.length;
  return [...changedTracks, if (more > 0) 'and ${formatCount(more)} more'];
}

/// What the merge does that gives the artist [oldName] the name of another one.
/// The albums it renames follow.
String artistMergeText(String oldName, ArtistMergePreview merge) {
  final into = merge.intoName;
  final changed = countText(merge.changedTracks, '1 track', 'tracks');
  final moved = [
    if (merge.movedAlbums > 0)
      countText(merge.movedAlbums, '1 album', 'albums'),
    if (merge.movedSingles > 0)
      countText(merge.movedSingles, '1 single', 'singles'),
  ];
  final move = merge.movedAlbums + merge.movedSingles == 1 ? 'moves' : 'move';
  final moves = moved.isEmpty ? '' : '${moved.join(' and ')} $move to $into. ';
  final afterwards = formatCount(merge.tracksAfterwards);
  return '${moves}The name changes on $changed, and $into then has '
      '$afterwards. $oldName is no longer listed.';
}

/// '“Live” becomes “Live (Quintet)”.'
String renamedAlbumText(RenamedAlbum album) =>
    '“${album.oldName}” becomes “${album.newName}”.';

const renamedAlbumsText =
    'Albums that both have are kept, not combined. These get another name:';

const mergeCannotBeUndoneText = "A merge can't be undone.";

const mergeUnreadMessage = "Couldn't load what the merge changes.";

String mergeNotNeededText(String name) =>
    'No other artist is called $name any more, so this rename will not merge '
    'anything.';
