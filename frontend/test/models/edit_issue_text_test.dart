import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/edit_issue_text.dart';
import 'package:frontend/models/library_scope.dart';

void main() {
  _questionTests();
  _headingTests();
  _messageTests();
  _mergeTests();
}

EditConflict _conflict({
  int? trackCount,
  int? count,
  List<String> changed = const [],
}) => EditConflict(
  entryId: 1,
  name: 'Night Drive',
  artist: 'Mira Velde',
  trackCount: trackCount,
  changedCount: count ?? changed.length,
  changedTracks: changed,
);

const _merge = MergeQuestion(
  entryId: 2,
  name: 'The Band',
  trackCount: 4,
  renamed: ArtistScope(artistId: 7),
  newName: 'nonet',
  question: 'Another artist is now called Nonet. Renaming would merge the two.',
);

void _questionTests() {
  test('a conflict asks whose version is kept, and a rename that would merge '
      'two artists asks that and never says that the server changed', () {
    expect(
      editQuestionName(_conflict(), mergesNothing: false),
      'Edit conflict',
    );
    expect(
      editQuestionText(_conflict()),
      '“Night Drive” changed on the server since you edited it. Keep your '
      'changes (re-apply them on top of the server version), or discard them '
      'and take the server version?',
    );

    expect(
      editQuestionName(_merge, mergesNothing: false),
      'Merge two artists?',
    );
    expect(
      editQuestionText(_merge),
      'Another artist is now called Nonet. Renaming would merge the two.',
    );
  });
}

void _headingTests() {
  test('a rename that merges nothing is headed as a rename, and a conflict '
      'keeps its heading', () {
    expect(
      editQuestionName(_merge, mergesNothing: true),
      'Rename this artist?',
    );
    expect(editQuestionName(_conflict(), mergesNothing: true), 'Edit conflict');
  });
}

void _messageTests() {
  test('in the list each edit says why it is there', () {
    expect(
      editIssueMessage(_conflict()),
      'Changed on the server since you edited it.',
    );
    expect(
      editIssueMessage(_conflict(trackCount: 11, changed: ['B', 'A'])),
      '2 of 11 tracks changed on the server since you edited them:',
    );
    expect(
      editIssueMessage(_conflict(trackCount: 1, changed: ['A'])),
      '1 of 1 track changed on the server since you edited it:',
    );
    final many = _conflict(
      trackCount: 2000,
      count: 1205,
      changed: ['A', 'B', 'C', 'D', 'E'],
    );
    expect(
      editIssueMessage(many),
      '1,205 of 2,000 tracks changed on the server since you edited them:',
    );
    expect(changedTrackLines(many), [
      'A',
      'B',
      'C',
      'D',
      'E',
      'and 1,200 more',
    ]);
    expect(changedTrackLines(_conflict(changed: ['B', 'A'])), ['B', 'A']);
    expect(
      editIssueMessage(_merge),
      'Another artist is now called Nonet. Renaming would merge the two.',
    );
    expect(
      editIssueMessage(
        const RejectedEdit(
          entryId: 3,
          name: 'Tidewater',
          artist: null,
          trackCount: null,
          reason: 'Locked.',
        ),
      ),
      'Locked.',
    );
    expect(
      editIssueMessage(
        const UnsavedEdit(
          entryId: 4,
          name: 'Tidewater',
          artist: null,
          trackCount: null,
          sentence: 'Not enough space.',
        ),
      ),
      'Not enough space.',
    );
  });
}

ArtistMergePreview _preview({
  int tracks = 8,
  int albums = 0,
  int singles = 0,
  int afterwards = 1204,
}) => ArtistMergePreview(
  into: const ArtistScope(artistId: 3),
  intoName: 'Nonet',
  changedTracks: tracks,
  movedAlbums: albums,
  movedSingles: singles,
  tracksAfterwards: afterwards,
  renamedAlbums: const [],
);

void _mergeTests() {
  test('a merge says how many tracks get the name, what moves, and how many '
      'tracks the other artist then has', () {
    for (final (merge, text) in [
      (
        _preview(albums: 3, singles: 2),
        '3 albums and 2 singles move to Nonet. The name changes on 8 tracks, '
            'and Nonet then has 1,204. The Band is no longer listed.',
      ),
      (
        _preview(tracks: 1, singles: 1),
        '1 single moves to Nonet. The name changes on 1 track, and Nonet '
            'then has 1,204. The Band is no longer listed.',
      ),
      (
        _preview(albums: 1, singles: 1, afterwards: 1),
        '1 album and 1 single move to Nonet. The name changes on 8 tracks, '
            'and Nonet then has 1. The Band is no longer listed.',
      ),
      (
        _preview(),
        'The name changes on 8 tracks, and Nonet then has 1,204. The Band is '
            'no longer listed.',
      ),
    ]) {
      expect(artistMergeText('The Band', merge), text);
    }
    expect(
      renamedAlbumText(
        const RenamedAlbum(
          albumId: 11,
          oldName: 'Live',
          newName: 'Live (The Band)',
        ),
      ),
      '“Live” becomes “Live (The Band)”.',
    );
  });
}
