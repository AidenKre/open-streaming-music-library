// An edit where this app does not know that no tag changed since the version it
// was made on: it asks the person, and writes nothing over what they never saw.
import 'package:drift/drift.dart' show QueryInterceptor;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _leftBatchTests();
  _hiddenChangeTests();
  _syncWhileReadingTests();
  _unknownFieldTests();
  _oldFormAnswerTests();
  _manyVersionsTests();
  _fileAloneTests();
}

Future<EditOutboxHarness> _offlineApp(
  EditServer server, {
  QueryInterceptor? interceptor,
}) async {
  final h = await EditOutboxHarness.onServer(
    testDatabase(interceptor: interceptor),
    server,
  );
  await h.sync();
  h.offline = true;
  return h;
}

Future<void> _send(EditOutboxHarness h) async {
  h.offline = false;
  await h.outbox.flush();
}

Future<void> _syncAndSend(EditOutboxHarness h) async {
  h.offline = false;
  await h.sync();
  await h.outbox.flush();
}

/// The status of each queued edit, by its track or its batch.
Future<Map<String, String>> _statuses(EditOutboxHarness h) async => {
  for (final entry in await h.entries())
    entry.uuidId ?? entry.batchId!: entry.status,
};

/// A track that another device moved out of the album of a waiting edit, with
/// the edited tag changed there too.
void _leftBatchTests() {
  test('a track that leaves an album edit still asks about the tag that '
      'another device changed', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server.change('a', {'genre': 'Pop', 'album': 'Evening'});

    await _syncAndSend(h);
    expect(server.valuesOf('genre')['a'], 'Pop');
    expect(await _statuses(h), {'a': PendingEditStatus.conflicted});
  });
}

/// A later edit of a track whose tag another device changed, where an earlier
/// waiting edit writes the same field and so hides that change.
void _hiddenChangeTests() {
  test('a later edit asks about a changed tag when its track leaves the rename '
      'before it', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.rename(theBand, 'Octet');
    await h.editTrack('a', {'artist': 'Solo'});
    server.change('a', {'artist': 'Guest', 'album_artist': 'Guest'});

    await _syncAndSend(h);
    expect(server.valuesOf('artist')['a'], 'Guest');
    expect(await _statuses(h), {'a': PendingEditStatus.conflicted});
  });

  test('a later edit asks about a changed tag when the rename before it is '
      'refused before any version check', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.rename(theBand, 'Octet');
    await h.editTrack('a', {'artist': 'Solo'});
    server
      ..change('a', {'artist': 'Guest'})
      ..answerOnce(operationConflict);

    await _syncAndSend(h);
    expect(server.valuesOf('artist')['a'], 'Guest');
    expect((await h.entries()).last.status, PendingEditStatus.conflicted);
  });

  test('a later edit asks about a changed tag when "Take server" drops its '
      'track from the rename before it', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    final rename = await h.rename(theBand, 'Octet');
    await h.editTrack('a', {'artist': 'Solo'});
    server.change('b', {'genre': 'Pop'});
    await _send(h);
    server.change('a', {'artist': 'Guest'});
    await h.sync();

    await h.outbox.resolveTakeServer((await h.batchEntry(rename)).id);
    await h.outbox.flush();
    expect(server.valuesOf('artist')['a'], 'Guest');
    expect(await _statuses(h), {'a': PendingEditStatus.conflicted});
  });
}

/// Runs [meanwhile] on the first converted track once an album edit has read
/// the versions of both, and then syncs. The request after that is answered
/// with a busy server, so what the app has stays as the read left it.
Future<({EditOutboxHarness h, EditServer server, String uuid})> _whileReading(
  void Function(EditServer server, String uuid) meanwhile,
) async {
  final server = EditServer();
  final h = await _offlineApp(server);
  await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
  server
    ..convert('a')
    ..convert('b');
  final read = server.http.onGetTrack;
  final reads = <String>[];
  server.http.onGetTrack = (uuid) async {
    reads.add(uuid);
    final answer = await read(uuid);
    if (reads.length == 2) {
      meanwhile(server, reads.first);
      await h.sync();
      server.answerOnce(serverBusy);
    }
    return answer;
  };
  await _send(h);
  return (h: h, server: server, uuid: reads.first);
}

/// A sync that comes while an album edit reads the newer versions.
void _syncWhileReadingTests() {
  test('a track that was deleted while its new version was read stays deleted '
      'and leaves the album edit', () async {
    final (:h, :server, :uuid) = await _whileReading(
      (server, uuid) => server.delete(uuid),
    );

    expect(await h.db.revisionOf(uuid), isNull);
    expect([
      for (final track in server.batches.last['tracks'] as List)
        (track as Map)['uuid_id'],
    ], isNot(contains(uuid)));
  });

  test('a version that a sync brought while an older one was read is not '
      'overwritten by it', () async {
    final (:h, :server, :uuid) = await _whileReading(
      (server, uuid) => server.convert(uuid),
    );

    expect(await h.db.revisionOf(uuid), server.tracks[uuid]!.revision);
    expect(server.batches.last['tracks'], hasLength(2));
  });
}

/// A field that the server offers and this app does not know.
void _unknownFieldTests() {
  for (final isAlbum in [false, true]) {
    test('${isAlbum ? 'an album edit' : 'an edit'} of a field that this app '
        'does not know asks about a newer version', () async {
      final server = EditServer();
      final h = await _offlineApp(server);
      isAlbum
          ? await h.editAll(firstAlbum, ['b', 'a'], {'composer': 'Mine'})
          : await h.editTrack('b', {'composer': 'Mine'});
      server.change('b', {'composer': 'Theirs'});

      await _send(h);
      expect(server.tracks['b']!.fields['composer'], 'Theirs');
      expect((await h.entries()).single.status, PendingEditStatus.conflicted);
    });
  }
}

/// A form that was open before a question and is saved as its answer.
void _oldFormAnswerTests() {
  for (final hasLaterEdit in [false, true]) {
    test('a form that did not show a changed tag asks again when saved as the '
        'answer${hasLaterEdit ? ', joined with a later edit' : ''}', () async {
      final server = EditServer();
      final h = await _offlineApp(server);
      await h.editTrack('b', {'title': 'Mine'});
      if (hasLaterEdit) {
        server.patches.loseAnswerOnce(saved: false);
        await _send(h);
        h.offline = true;
        await h.editTrack('b', {'track_number': 7});
      }
      final seen = await h.db.readEditableColumns('b');
      server.change('b', {'genre': 'Pop'});
      await _send(h);

      await h.outbox.enqueue(
        uuidId: 'b',
        edit: const MetadataEdit.empty()
            .set('title', 'Mine 2')
            .set('genre', 'Rock'),
        writeMode: EditWriteMode.dbOnly,
        baseRevision: 1,
        seenTags: seen,
      );
      await _send(h);
      expect(server.valuesOf('genre')['b'], 'Pop');
      expect((await h.entries()).first.status, PendingEditStatus.conflicted);
    });
  }
}

/// An album edit whose tracks were all converted.
void _manyVersionsTests() {
  test('the new versions of the tracks of an album edit are stored with one '
      'update of the search', () async {
    final server = EditServer();
    final log = StatementLog();
    final h = await _offlineApp(server, interceptor: log);
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server
      ..convert('a')
      ..convert('b');
    final read = server.http.onGetTrack;
    server.http.onGetTrack = (uuid) {
      // Nothing is saved after the read, so nothing else is written.
      if (uuid == 'b') server.answerOnce(serverBusy);
      return read(uuid);
    };
    log.statements.clear();

    await _send(h);
    expect((await h.db.revisionOf('a'), await h.db.revisionOf('b')), (2, 3));
    expect(
      log.countMatching(
        (sql) => sql.startsWith('INSERT INTO fts_tracks(rowid'),
      ),
      1,
    );
  });
}

/// A save that only writes the file, and a track that changed more than once.
void _fileAloneTests() {
  test('a file-only save is sent again when another device changed a tag and '
      'changed it back', () async {
    final server = EditServer();
    final h = await _offlineApp(server);
    await h.editTrack('b', {}, mode: EditWriteMode.dbAndMaster);
    server
      ..change('b', {'title': 'Oops'})
      ..change('b', {'title': 'Dawn'});

    await _send(h);
    expect(server.patched, [('b', 1), ('b', 3)]);
    expect(await h.entries(), isEmpty);
  });
}
