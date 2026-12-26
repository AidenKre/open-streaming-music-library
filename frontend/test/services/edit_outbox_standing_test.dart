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
  _batchStandingTests();
  _queuedWriteTests();
}

void _standingTests() {
  test('an edit is saved once the server has it, is held when the answer is '
      'lost, and is unresolved when it is refused or in conflict', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);

    final aEntry = await h.editTrack('a', {'title': 'One'});
    expect(await h.outbox.sendTrackEdit(aEntry!), EditStanding.saved);

    server.patches.loseAnswerOnce(saved: false);
    final bEntry = await h.editTrack('b', {'title': 'Two'});
    expect(await h.outbox.sendTrackEdit(bEntry!), EditStanding.held);

    server.patches
      ..answerOnce((200, {'uuid_id': 'b', 'revision': 9}))
      ..answerOnce((422, {'detail': 'No.'}));
    final cEntry = await h.editTrack('c', {'title': 'Three'});
    expect(await h.outbox.sendTrackEdit(cEntry!), EditStanding.unresolved);

    server.change('s', {'title': 'Theirs'});
    final sEntry = await h.editTrack('s', {'title': 'Four'});
    expect(await h.outbox.sendTrackEdit(sEntry!), EditStanding.unresolved);
  });

  test('of two edits of a track the newer one counts', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    server.change('a', {'title': 'Theirs'});
    await h.editTrack('a', {'title': 'Mine'});
    await h.outbox.flush();
    final aEntry2 = await h.editTrack('a', {'genre': 'Jazz'});
    expect(await h.outbox.sendTrackEdit(aEntry2!), EditStanding.held);
    h.offline = true;
    expect(await h.outbox.sendTrackEdit(aEntry2!), EditStanding.waiting);
  });

  test('an edit is told as saved while the edit of an album is still being '
      'sent, and one behind that edit while the next album is', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    final album = server.holdOnce();
    await h.editAll(otherAlbum, ['c'], {'genre': 'Jazz'});
    final aEntry3 = await h.editTrack('a', {'title': 'One'});
    expect(await h.outbox.sendTrackEdit(aEntry3!), EditStanding.saved);

    await album.arrived;
    final cEntry2 = await h.editTrack('c', {'title': 'Two'});
    final nextAlbum = server.holdOnce();
    await h.editAll(singles, ['s'], {'genre': 'Jazz'});
    final behind = h.outbox.sendTrackEdit(cEntry2!);
    album.release();
    expect(await behind, EditStanding.saved);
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
    final aEntry4 = await h.editTrack('a', {'title': 'One'});
    expect(await h.outbox.sendTrackEdit(aEntry4!), EditStanding.waiting);
    h.offline = true;
    expect(await h.outbox.sendTrackEdit(aEntry4!), EditStanding.waiting);
    expect(server.patched, isEmpty);
  });
}

void _batchStandingTests() {
  test('a batch is saved, is saving once the server took it, or is held when '
      'the server is busy', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    final saved = await h.editAll(singles, ['s'], {'genre': 'Jazz'});
    expect(await h.outbox.sendBatch(saved), EditStanding.saved);
    server.acceptOnce();
    final taken = await h.editAll(otherAlbum, ['c'], {'genre': 'Jazz'});
    expect(await h.outbox.sendBatch(taken), EditStanding.saving);
    // The pass that sent it is over, so it cannot also send the next one.
    await h.outbox.sendBatches();
    server.answerOnce(serverBusy);
    final held = await h.editAll(firstAlbum, ['a', 'b'], {'genre': 'Jazz'});
    expect(await h.outbox.sendBatch(held), EditStanding.held);
    h.offline = true;
    expect(await h.outbox.sendBatch(held), EditStanding.waiting);
  });

  test('an unresolved batch has the reason of the server, or the first three '
      'tracks that changed there, until the person has answered', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    server.answerOnce(nameInUse);
    final refused = await h.editAll(singles, ['s'], {'genre': 'Jazz'});
    expect(await h.outbox.sendBatch(refused), EditStanding.unresolved);
    expect(await h.outbox.unresolvedSentence(refused), 'The name is taken.');

    server.change('c', {'title': 'Theirs'});
    final one = await h.editAll(otherAlbum, ['c'], {'genre': 'Jazz'});
    expect(await h.outbox.sendBatch(one), EditStanding.unresolved);
    expect(
      await h.outbox.unresolvedSentence(one),
      'Not saved. This track was changed on the server: Dusk.',
    );
    await h.takeBack(one);
    expect(await h.outbox.unresolvedSentence(one), isNull);

    for (final uuid in ['a', 'b', 's']) {
      server.change(uuid, {'title': 'Theirs'});
    }
    final all = await h.editAll(
      theBand,
      ['a', 'b', 'c', 's'],
      {'genre': 'Jazz'},
    );
    expect(await h.outbox.sendBatch(all), EditStanding.unresolved);
    expect(
      await h.outbox.unresolvedSentence(all),
      'Not saved. These tracks were changed on the server: Alone, Dawn, Dusk '
      'and 1 more.',
    );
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
