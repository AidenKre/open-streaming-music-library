// The unsent edits that need the person, as the app names them.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/artist_merge_preview.dart';
import 'package:frontend/services/edit_issues.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/steered_reads.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _groupTests();
  _batchTests();
  _nameTests();
  _mergeTests();
}

Future<EditOutboxHarness> _app(
  EditServer server, {
  bool failsToNameTracks = false,
}) {
  final db = testDatabase();
  return EditOutboxHarness.onServer(
    db,
    server,
    overrides: [
      browseRepositoryProvider.overrideWithValue(
        SteeredReads(db)..areTracksByIdFailing = failsToNameTracks,
      ),
    ],
  );
}

Future<List<EditIssue>> _issues(EditOutboxHarness h) =>
    readTestProvider(h.container, editIssuesProvider);

void _groupTests() {
  test('an edit is listed while it is in conflict, rejected or kept with a '
      'sentence of the server, and not while it only waits, is taken from the '
      'server or runs there', () async {
    final h = await _app(EditServer());
    h.offline = true;
    for (final uuid in ['s', 'c', 'b', 'a']) {
      await h.editTrack(uuid, {'genre': 'Jazz'});
    }
    final [first, second, third, fourth] = [
      for (final entry in await h.entries()) entry.id,
    ];
    Future<void> set(int id, String status, [String? reason]) =>
        (h.db.update(h.db.pendingEdits)..where((t) => t.id.equals(id))).write(
          PendingEditsCompanion(
            status: Value(status),
            rejectionReason: Value(reason),
          ),
        );
    await set(first, 'pending', 'The disk is full.');
    await set(second, 'rejected', 'Locked.');
    await set(third, 'conflicted');

    expect(await _issues(h), [
      UnsavedEdit(
        entryId: first,
        name: 'Alone',
        artist: 'The Band',
        trackCount: null,
        sentence: 'The disk is full.',
      ),
      RejectedEdit(
        entryId: second,
        name: 'Dusk',
        artist: 'The Band',
        trackCount: null,
        reason: 'Locked.',
      ),
      EditConflict(
        entryId: third,
        name: 'Dawn',
        artist: 'The Band',
        trackCount: null,
        changedTracks: const [],
      ),
    ]);

    await set(second, 'rejected');
    expect(
      ((await _issues(h))[1] as RejectedEdit).reason,
      'Rejected by the server',
    );

    await set(first, 'take_server', 'The disk is full.');
    await set(second, 'sent', 'Locked.');
    expect(
      [for (final issue in await _issues(h)) issue.entryId],
      [third],
      reason: '$fourth has nothing to say',
    );
  });
}

void _batchTests() {
  test('an album in conflict is one entry with the tracks that changed, by '
      'name; one this device does not know is there too', () async {
    final server = EditServer();
    final h = await _app(server);
    final id = await h.editAll(
      firstAlbum,
      ['b', 'a'],
      {'album': 'Sunrise', 'genre': 'Jazz'},
    );
    server
      ..change('b', {'genre': 'Theirs'})
      ..add(
        const SeedTrack(
          uuid: 'n',
          title: 'Night',
          artistId: 7,
          artist: 'The Band',
          albumId: 3,
          album: 'Morning',
        ),
      );
    await h.outbox.flush();

    expect(await _issues(h), [
      EditConflict(
        entryId: (await h.batchEntry(id)).id,
        name: 'Morning',
        artist: 'The Band',
        trackCount: 3,
        changedTracks: const ['Dawn', 'Unknown track'],
      ),
    ]);
  });

  test('a rejected edit of an artist and one of an album that the server could '
      'not save are one entry each, with their number of tracks', () async {
    final server = EditServer();
    final h = await _app(server);
    final artist = await h.editAll(
      theBand,
      ['a', 'b', 'c', 's'],
      {'artist': 'Quintet'},
    );
    server.answerOnce((422, {'detail': 'Locked.'}));
    await h.outbox.flush();
    final album = await h.editAll(firstAlbum, ['a', 'b'], {'genre': 'Jazz'});
    server.answerOnce(diskFull);
    await h.outbox.flush();

    expect(await _issues(h), [
      RejectedEdit(
        entryId: (await h.batchEntry(artist)).id,
        name: 'The Band',
        artist: null,
        trackCount: 4,
        reason: 'Locked.',
      ),
      UnsavedEdit(
        entryId: (await h.batchEntry(album)).id,
        name: 'Morning',
        artist: 'The Band',
        trackCount: 2,
        sentence: 'Not enough space. Nothing was changed.',
      ),
    ]);
  });

  test('an edit whose tracks are all gone has no number of tracks', () async {
    final h = await _app(EditServer());
    h.offline = true;
    await h.editAll(firstAlbum, ['a', 'b'], {'genre': 'Jazz'});
    await h.db.rejectUnsentEditsOfDeletedTracks(['a', 'b']);
    final issue = (await _issues(h)).single;
    expect(issue, isA<RejectedEdit>());
    expect((issue.name, issue.trackCount), ('Morning', null));
  });
}

void _nameTests() {
  test('a track that this device cannot look up has the name it had before the '
      'edit, else none, and never its id', () async {
    final h = await _app(EditServer(), failsToNameTracks: true);
    h.offline = true;
    await h.editTrack('a', {'title': 'Midday'});
    await h.editTrack('b', {'title': 'Daybreak'});
    await h.db
        .update(h.db.pendingEdits)
        .write(const PendingEditsCompanion(status: Value('conflicted')));
    await (h.db.update(h.db.pendingEdits)..where((t) => t.uuidId.equals('b')))
        .write(const PendingEditsCompanion(originalValuesJson: Value(null)));

    expect(
      [for (final issue in await _issues(h)) (issue.name, issue.artist)],
      [('Noon', 'The Band'), ('Unknown track', null)],
    );
  });
}

void _mergeTests() {
  test('a rename that would merge two artists is a question about the artist '
      'by the old name, and says what the merge does though the library shows '
      'it already', () async {
    final server = EditServer();
    final h = await _app(server);
    final id = await h.renameThatAsks(server);
    expect(await h.artists(), {3: 'Nonet'}, reason: 'the merge shows');

    final question = (await _issues(h)).single as MergeQuestion;
    expect(
      question,
      MergeQuestion(
        entryId: (await h.batchEntry(id)).id,
        name: 'The Band',
        trackCount: 4,
        renamed: theBand,
        newName: 'nonet',
        question:
            'Another artist is now called Nonet. Renaming would merge the '
            'two.',
      ),
    );
    final before = await h.catalog();
    expect(
      await readTestProvider(h.container, queuedMergeProvider(question)),
      ArtistMergePreview(
        into: const ArtistScope(artistId: 3),
        intoName: 'Nonet',
        changedTracks: 4,
        movedAlbums: 2,
        movedSingles: 1,
        tracksAfterwards: 5,
        renamedAlbums: const [
          RenamedAlbum(
            albumId: 3,
            oldName: 'Morning',
            newName: 'Morning (The Band)',
          ),
        ],
      ),
    );
    expect(await h.catalog(), before, reason: 'reading it changes nothing');
  });
}
