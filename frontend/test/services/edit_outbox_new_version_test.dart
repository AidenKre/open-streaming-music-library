// An edit that meets a newer version of its tracks: it is sent on that version
// while no tag changed, and asks the person where one did.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/test_database.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _convertedTests();
  _changedTagTests();
  _openFormTests();
  _fileOnlyTests();
  _keptTests();
  _keptRenameTests();
  _keptAlbumTests();
}

/// An app that is offline and has the library of [server].
Future<EditOutboxHarness> _offlineApp(EditServer server) async {
  final h = await EditOutboxHarness.onServer(testDatabase(), server);
  await h.sync();
  h.offline = true;
  return h;
}

Future<void> _send(EditOutboxHarness h) async {
  h.offline = false;
  await h.outbox.flush();
}

/// The status of each queued edit, by its track or its batch.
Future<Map<String, String>> _statuses(EditOutboxHarness h) async => {
  for (final entry in await h.entries())
    entry.uuidId ?? entry.batchId!: entry.status,
};

/// The base revisions each batch request named, by track.
List<Map<Object?, Object?>> _bases(EditServer server) => [
  for (final body in server.batches)
    {
      for (final track in body['tracks'] as List)
        (track as Map)['uuid_id']: track['base_revision'],
    },
];

void _convertedTests() {
  test('a title edit of a track that was converted meanwhile is sent again on '
      'the new version and saved', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.editTrack('b', {'title': 'Mine'});
    server.convert('b');

    await _send(h);
    expect(server.patched, [('b', 1), ('b', 2)]);
    expect(server.valuesOf('title')['b'], 'Mine');
    expect(await h.entries(), isEmpty);
    expect((await h.track('b')).revision, 3);
  });

  test('an album edit with one converted track is saved as a whole, that track '
      'alone on its new version', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server.convert('a');

    await _send(h);
    expect(_bases(server), [
      {'b': 1, 'a': 1},
      {'b': 1, 'a': 2},
    ]);
    expect(server.valuesOf('genre'), containsPair('a', 'Jazz'));
    expect(server.valuesOf('genre'), containsPair('b', 'Jazz'));
    expect(await h.entries(), isEmpty);
  });
}

void _changedTagTests() {
  test('an edit asks when another device changed a tag of its track, and one '
      'of a converted track beside it is saved', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.editTrack('a', {'title': 'Mine a'});
    await h.editTrack('b', {'title': 'Mine b'});
    server
      ..convert('a')
      ..change('b', {'title': 'Theirs'});

    await _send(h);
    expect(await _statuses(h), {'b': PendingEditStatus.conflicted});
    expect(server.valuesOf('title')['a'], 'Mine a');
    expect(server.valuesOf('title')['b'], 'Theirs');
  });

  test('an album edit asks as a whole when one track was converted and another '
      'one retagged, and the next album is saved', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    final asks = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    await h.editAll(otherAlbum, ['c'], {'genre': 'Jazz'});
    server
      ..convert('a')
      ..change('b', {'title': 'Theirs'})
      ..convert('c');

    await _send(h);
    expect(await _statuses(h), {asks: PendingEditStatus.conflicted});
    expect(server.valuesOf('genre'), containsPair('a', null));
    expect(server.valuesOf('genre'), containsPair('c', 'Jazz'));
  });

  test('a tag change that a sync brought before the edits could be sent is '
      'still asked about', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.editTrack('b', {'title': 'Mine b'});
    await h.editTrack('a', {'title': 'Mine a'});
    final album = await h.editAll(otherAlbum, ['c'], {'genre': 'Jazz'});
    server
      ..change('b', {'title': 'Theirs'})
      ..convert('a')
      ..change('c', {'title': 'Theirs'})
      ..patches.answerOnce(serverBusy)
      ..answerOnce(serverBusy);

    h.offline = false;
    await h.sync();
    await h.outbox.flush();
    expect(await _statuses(h), {
      'b': PendingEditStatus.conflicted,
      album: PendingEditStatus.conflicted,
    });
    expect(server.valuesOf('title')['b'], 'Theirs');
    expect(server.valuesOf('title')['a'], 'Mine a');
  });
}

/// A form opened before another device's change, which a sync brings while it
/// is open.
void _openFormTests() {
  test('a saved form is sent on the version of a conversion that came while it '
      'was open, and asks about a tag that did', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    final seenA = await h.db.readEditableColumns('a');
    final seenB = await h.db.readEditableColumns('b');
    server
      ..convert('a')
      ..change('b', {'title': 'Theirs'});
    h.offline = false;
    await h.sync();
    h.offline = true;
    for (final (uuid, seen) in [('a', seenA), ('b', seenB)]) {
      await h.outbox.enqueue(
        uuidId: uuid,
        edit: const MetadataEdit.empty().set('title', 'Mine'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 1,
        seenTags: seen,
      );
    }

    await _send(h);
    expect(server.patched, [('a', 2), ('b', 1)]);
    expect(await _statuses(h), {'b': PendingEditStatus.conflicted});
    expect(server.valuesOf('title')['b'], 'Theirs');
  });

  for (final isRename in [false, true]) {
    test('${isRename ? 'a rename' : 'an album edit'} of a form that was open '
        'during a conversion is saved at the first try', () async {
      final server = EditServer();
      final h = await _offlineApp(server);
      final seen = {
        for (final uuid in ['a', 'b', 'c', 's'])
          uuid: await h.db.readEditableColumns(uuid),
      };
      const revisions = {'a': 1, 'b': 1, 'c': 1, 's': 1};
      server.convert('a');
      h.offline = false;
      await h.sync();
      h.offline = true;
      if (isRename) {
        await h.outbox.enqueueArtistRename(
          theBand,
          'Octet',
          mergeWith: null,
          writeMode: EditWriteMode.dbOnly,
          seenRevisions: revisions,
          seenTags: seen,
        );
      } else {
        await h.outbox.enqueueBatch(
          target: firstAlbum,
          tracks: [
            for (final uuid in ['b', 'a'])
              BatchEditTrack(uuidId: uuid, baseRevision: 1),
          ],
          edit: const MetadataEdit.empty().set('genre', 'Jazz'),
          writeMode: EditWriteMode.dbOnly,
          seenTags: seen,
        );
      }

      await _send(h);
      expect(server.batches, hasLength(1));
      expect(server.conflicts, 0);
      expect(await h.entries(), isEmpty);
    });
  }
}

/// An edit that changes no tag and only has the server write the file.
void _fileOnlyTests() {
  test('a file-only save whose answer was lost ends as saved and is not '
      'written again', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.editTrack('b', {}, mode: EditWriteMode.dbAndMaster);
    server.patches.loseAnswerOnce(saved: true);

    await _send(h);
    await h.outbox.flush();
    expect(server.tracks['b']!.revision, 2);
    expect(await h.entries(), isEmpty);
  });

  for (final isSynced in [false, true]) {
    test('a file-only save of a track that was converted is sent again and not '
        'taken as written${isSynced ? ', after a sync too' : ''}', () async {
      final server = EditServer();
      final h = await _offlineApp(server);
      await h.editTrack('b', {}, mode: EditWriteMode.dbAndMaster);
      server.convert('b');

      h.offline = false;
      if (isSynced) {
        server.patches.answerOnce(serverBusy);
        await h.sync();
      }
      await h.outbox.flush();
      expect(server.patched.last, ('b', 2));
      expect(server.tracks['b']!.revision, 3);
      expect(await h.entries(), isEmpty);
    });
  }
}

/// A conflict the person answers with "Keep mine", with a rename behind it
/// that lists the track.
void _keptTests() {
  test('a rename behind a kept edit that is then refused asks nothing about '
      'the answered change', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.editTrack('b', {'title': 'Mine'});
    final rename = await h.rename(theBand, 'Octet');
    server.change('b', {'genre': 'Pop'});
    await _send(h);
    server.patches.answerOnce(nameInUse);

    await h.outbox.resolveKeepMine((await h.entries()).first.id);
    expect(server.saved, [rename]);
    expect(server.conflicts, 1);
    expect(server.valuesOf('artist').values.toSet(), {'Octet'});
  });

  test('a rename that takes back the tracks of a refused album edit asks '
      'nothing about the answered change', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    final album = await h.editAll(
      firstAlbum,
      ['b', 'a'],
      {'artist': 'Other', 'album_artist': 'Other'},
    );
    final rename = await h.rename(theBand, 'Octet');
    server.change('a', {'genre': 'Pop'});
    await _send(h);
    server.answerOnce(nameInUse);

    await h.outbox.resolveKeepMine((await h.batchEntry(album)).id);
    expect(server.saved, [rename]);
    expect(server.conflicts, 1);
    expect(server.valuesOf('artist').values.toSet(), {'Octet'});
  });

  test('a conversion after "Keep mine" asks nothing again', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.editTrack('b', {'title': 'Mine'});
    server.change('b', {'title': 'Theirs'});
    await _send(h);
    h.offline = true;
    await h.outbox.resolveKeepMine((await h.entries()).single.id);
    server.convert('b');

    await _send(h);
    expect(server.conflicts, 2);
    expect(server.valuesOf('title')['b'], 'Mine');
    expect(await h.entries(), isEmpty);
  });
}

/// A kept edit that is saved, and a rename behind it that lists its track.
void _keptRenameTests() {
  test('a rename behind a kept edit that is saved asks nothing about the '
      'answered change, after a conversion too', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.editTrack('b', {'title': 'Mine'});
    await h.rename(theBand, 'Octet');
    server.change('b', {'title': 'Theirs'});
    await _send(h);
    h.offline = true;
    await h.outbox.resolveKeepMine((await h.entries()).first.id);
    server.convert('b');

    await _send(h);
    await h.outbox.sendBatches();
    expect(await h.entries(), isEmpty);
    expect(server.valuesOf('artist').values.toSet(), {'Octet'});
    expect(server.valuesOf('title')['b'], 'Mine');
  });

  for (final isRefused in [false, true]) {
    test('a rename behind a kept album edit that is '
        '${isRefused ? 'then refused' : 'saved'} asks nothing about the '
        'answered change', () async {
      final server = EditServer();
      final h = await _offlineApp(server);
      final album = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      final rename = await h.rename(theBand, 'Octet');
      server.change('a', {'genre': 'Pop'});
      await _send(h);
      if (isRefused) server.answerOnce(nameInUse);

      await h.outbox.resolveKeepMine((await h.batchEntry(album)).id);
      expect(server.saved, [if (!isRefused) album, rename]);
      expect(server.conflicts, 1);
    });
  }
}

void _keptAlbumTests() {
  test('a conversion after "Keep mine" on an album edit asks nothing '
      'again', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    final album = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server.change('b', {'genre': 'Pop'});
    await _send(h);
    await h.sync();
    h.offline = true;
    await h.outbox.resolveKeepMine((await h.batchEntry(album)).id);
    server.convert('b');

    await _send(h);
    expect(server.conflicts, 2);
    expect(await h.entries(), isEmpty);
  });
}
