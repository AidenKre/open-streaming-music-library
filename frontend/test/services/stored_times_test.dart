// The times stored with edits, play history and the queue are the app clock's.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/history/history_providers.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/fake_clock.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

const _start = 1234567890123;

typedef _Rig = ({AppDatabase db, FakeClock clock, ProviderContainer app});

_Rig _rig() {
  final db = testDatabase();
  final clock = FakeClock(startUtcMs: _start);
  final app = testContainer(db: db, offline: true, clock: clock);
  return (db: db, clock: clock, app: app);
}

void _editTests() {
  test('an edit of a track and a batch have the time they were made', () async {
    final (:db, :clock, :app) = _rig();
    final h = await EditOutboxHarness.seeded(db, container: app);
    await h.editTrack('c', {'genre': 'Folk'});
    clock.advance(const Duration(seconds: 5));
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    expect(
      [for (final entry in await h.entries()) entry.updatedAt],
      [_start, _start + 5000],
    );
  });
}

HistoryEventPayload _play(String uuid, double seconds) => HistoryEventPayload(
  eventUuid: uuid,
  kind: 'play',
  entityType: 'track',
  entityRef: 'track-1',
  occurredAt: 1000,
  secondsPlayed: seconds,
  trackLength: 200,
);

void _historyTests() {
  test('a play that is held back and one replaced by the version of the '
      'server have the time of it', () async {
    final (:db, :clock, :app) = _rig();
    final token = await seedTestBinding(db);
    final history = app.read(historyRepositoryProvider);
    await history.insertLocal(token, _play('held', 30));
    await history.insertLocal(token, _play('replaced', 30));

    await history.recordFailure(token, 'held', reason: 'rejected');
    clock.advance(const Duration(seconds: 5));
    await history.keepServerVersion(
      token,
      HistoryServerEvent(
        payload: _play('replaced', 99),
        revision: 3,
        receivedAt: 8000,
      ),
    );

    final held = await db.select(db.historySyncFailures).getSingle();
    final replaced = await db.select(db.historyConflictArchive).getSingle();
    expect((held.failedAt, replaced.archivedAt), (_start, _start + 5000));
  });
}

void _queueTests() {
  test('a queue has the second it was last changed', () async {
    final (:db, :clock, :app) = _rig();
    await EditOutboxHarness.seeded(db, container: app);
    final queue = app.read(queueRepositoryProvider);
    final id = await queue.createSessionFromExplicitList(
      sourceType: 'test',
      trackUuids: ['a', 'b'],
    );
    Future<int> changedAt() async => (await (db.select(
      db.queueSessions,
    )..where((t) => t.id.equals(id))).getSingle()).updatedAt;
    expect(await changedAt(), 1234567890);

    clock.advance(const Duration(seconds: 5));
    await queue.appendManualItems(id, ['c']);
    expect(await changedAt(), 1234567895);
  });
}

void main() {
  _editTests();
  _historyTests();
  _queueTests();
}
