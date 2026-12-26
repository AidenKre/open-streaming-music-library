// What a save of one track is told: at once while offline, and about the edit
// that was saved, not about an older one of the track.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/edit_outbox.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/run_async_until.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

void main() {
  _offlineTests();
  _ownEditTests();
}

void _offlineTests() {
  test('offline, an edit is told as waiting without waiting for the check of '
      'the server that is under way', () async {
    final db = testDatabase();
    final gate = ControlledGate(db);
    addTearDown(gate.dispose);
    final h = await EditOutboxHarness.seeded(
      db,
      container: testContainer(db: db, gate: gate.gate, offline: true),
    );
    unawaited(gate.gate.startConnection('http://test'));
    await gate.nextProbe(after: 0, url: 'http://test');
    final id = await h.editTrack('a', {'title': 'One'});

    expect(
      await withinTurns(
        h.outbox.sendTrackEdit(id!),
        reason: 'the answer while the check is out',
      ),
      EditStanding.waiting,
    );
  });
}

void _ownEditTests() {
  test('an edit is told as saved while an older refused edit of the track is '
      'still listed', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    server.patches.loseAnswerOnce(saved: false);
    final older = await h.editTrack('a', {'title': 'One'});
    await h.outbox.flush();
    final newer = await h.editTrack('a', {'genre': 'Jazz'});
    server.patches.answerOnce((422, {'detail': 'No.'}));

    expect(await h.outbox.sendTrackEdit(newer!), EditStanding.saved);
    expect([for (final e in await h.entries()) e.id], [older]);
  });
}
