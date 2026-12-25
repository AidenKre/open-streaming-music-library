import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/queue_repository.dart';

import '../helpers/library_seed.dart';
import '../helpers/queue_fixtures.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import '../helpers/test_sync_service.dart';

SeedTrack _track(String uuid) => placedTrack(uuid, (1, 'Artist'), (1, 'Album'));

Map<String, Object?> _deletion(String uuid, int revision) => {
  'type': 'delete',
  'revision': revision,
  'uuid_id': uuid,
  'track': null,
};

void main() {
  late AppDatabase db;
  late QueueRepository repo;
  late String token;

  setUp(() async {
    db = testDatabase();
    token = await seedTestBinding(db);
    repo = QueueRepository(db);
  });

  test('a page that deletes 500 tracks, a change of another between them, '
      'gives each entry that stays its place once and lands on the next track '
      'that is left', () async {
    // One of each five stays; the playing one, t300, goes.
    final uuids = [for (var i = 0; i < 625; i++) 't$i'];
    final deleted = [
      for (var i = 0; i < 625; i++)
        if (i % 5 != 4) uuids[i],
    ];
    await seedLibrary(db, uuids.map(_track).toList());
    final sessionId = await repo.createSessionFromExplicitList(
      sourceType: 'test',
      trackUuids: uuids,
      currentIndex: 300,
    );
    await repo.updatePlaybackCursor(
      sessionId: sessionId,
      currentItemId: (await repo.getPlayOrderItemIds(sessionId))[300],
      positionMs: 8000,
    );
    final writes = await watchPlaceWrites(db);

    final result = await syncEntries(db, token, [
      for (final (i, uuid) in deleted.take(250).indexed) _deletion(uuid, i + 1),
      seedTrackEntry(_track('new'), revision: 251),
      for (final (i, uuid) in deleted.skip(250).indexed)
        _deletion(uuid, 252 + i),
    ], queueRepository: repo);

    // Each entry has a place in play order and one among its kind.
    expect(await writes.mostPerEntry(), 2);
    final left = await repo.getPlaybackEntries(sessionId);
    expect(
      [for (final e in left) (e.uuidId, e.playPosition, e.canonicalPosition)],
      [for (var i = 0; i < 125; i++) ('t${5 * i + 4}', i, i)],
    );
    final landed = (await repo.getActiveSessionSnapshot())!;
    expect(landed.currentItem?.uuidId, 't304');
    expect(landed.session.currentPositionMs, 0);
    expect(result.affectedQueueSessionIds, {sessionId});
    expect(result.endedQueueSessionIds, isEmpty);
    expect(result.deletedTrackUuids, deleted.toSet());
  });
}
