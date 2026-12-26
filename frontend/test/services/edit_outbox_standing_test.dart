// Where the edit of a track stands once it was tried, and whether a write of
// its file still waits.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/services/edit_outbox.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/run_async_until.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

void main() {
  _standingTests();
  _queuedWriteTests();
}

void _standingTests() {
  test('an edit is saved once the server has it, is held when the answer is '
      'lost, and is unresolved when it is refused or in conflict', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);

    await h.editTrack('a', {'title': 'One'});
    expect(await h.outbox.sendTrackEdit('a'), TrackEditStanding.saved);

    server.patches.loseAnswerOnce(saved: false);
    await h.editTrack('b', {'title': 'Two'});
    expect(await h.outbox.sendTrackEdit('b'), TrackEditStanding.held);

    server.patches
      ..answerOnce((200, {'uuid_id': 'b', 'revision': 9}))
      ..answerOnce((422, {'detail': 'No.'}));
    await h.editTrack('c', {'title': 'Three'});
    expect(await h.outbox.sendTrackEdit('c'), TrackEditStanding.unresolved);

    server.change('s', {'title': 'Theirs'});
    await h.editTrack('s', {'title': 'Four'});
    expect(await h.outbox.sendTrackEdit('s'), TrackEditStanding.unresolved);
  });

  test('of two edits of a track the newer one counts', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    server.change('a', {'title': 'Theirs'});
    await h.editTrack('a', {'title': 'Mine'});
    await h.outbox.flush();
    await h.editTrack('a', {'genre': 'Jazz'});
    expect(await h.outbox.sendTrackEdit('a'), TrackEditStanding.held);
    h.offline = true;
    expect(await h.outbox.sendTrackEdit('a'), TrackEditStanding.waiting);
  });

  test('an edit is told as saved while the edit of an album is still being '
      'sent, and one behind that edit while the next album is', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    final album = server.holdOnce();
    await h.editAll(otherAlbum, ['c'], {'genre': 'Jazz'});
    await h.editTrack('a', {'title': 'One'});
    expect(await h.outbox.sendTrackEdit('a'), TrackEditStanding.saved);

    await album.arrived;
    await h.editTrack('c', {'title': 'Two'});
    final nextAlbum = server.holdOnce();
    await h.editAll(singles, ['s'], {'genre': 'Jazz'});
    final behind = h.outbox.sendTrackEdit('c');
    album.release();
    expect(await behind, TrackEditStanding.saved);
    expect(server.valuesOf('title')['c'], 'Two');
    await nextAlbum.arrived;
    expect(server.saved, hasLength(1));
    nextAlbum.release();
    await h.outbox.flush();
    expect(server.saved, hasLength(2));
  });

  test('an edit waits while the app is offline, and while the server is not '
      'known to be the right one', () async {
    final server = EditServer();
    final db = testDatabase();
    // No connection is started, so none is ever verified.
    final gate = ControlledGate(db);
    addTearDown(gate.dispose);
    final h = await EditOutboxHarness.seeded(
      db,
      container: testContainer(
        db: db,
        api: server.http.client,
        gate: gate.gate,
        offline: false,
      ),
    );
    await h.editTrack('a', {'title': 'One'});
    expect(await h.outbox.sendTrackEdit('a'), TrackEditStanding.waiting);
    h.offline = true;
    expect(await h.outbox.sendTrackEdit('a'), TrackEditStanding.waiting);
    expect(server.patched, isEmpty);
  });
}

void _queuedWriteTests() {
  test(
    'whether a file write of the track waits is told as it changes',
    () async {
      final h = await EditOutboxHarness.onServer(testDatabase(), EditServer());
      final told = <bool>[];
      final watch = h.outbox.watchPendingMasterWrite('a').listen(told.add);
      addTearDown(watch.cancel);
      Future<void> tells(List<bool> expected) => turnsUntil(
        () => told.length >= expected.length,
        reason: '$expected after $told',
      ).then((_) => expect(told, expected));

      await tells([false]);
      await h.editTrack('b', {'title': 'X'}, mode: EditWriteMode.dbAndMaster);
      await h.editTrack('a', {'title': 'X'});
      await h.editTrack('a', {'title': 'Y'}, mode: EditWriteMode.dbAndMaster);
      await tells([false, true]);
      await h.outbox.flush();
      await tells([false, true, false]);
    },
  );
}
