import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/queue_repository.dart';

import '../helpers/library_fixture.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';

late AppDatabase _db;
late QueueRepository _repo;

Future<int> _session(List<String> uuids) =>
    _repo.createSessionFromExplicitList(sourceType: 'test', trackUuids: uuids);

/// Each entry in play order: its track, its kind and its place among its kind.
Future<List<String>> _stored(int sessionId) async => [
  for (final e in await _repo.getPlaybackEntries(sessionId))
    '${e.playPosition} ${e.uuidId} ${e.queueType} ${e.canonicalPosition}',
];

void main() {
  setUp(() async {
    _db = testDatabase();
    await seedTestBinding(_db);
    _repo = QueueRepository(_db);
    await LibraryFixture(_db).insertSingles(['a', 'b', 'c', 'x', 'y', 'z']);
  });

  _removalTests();
  _failureTests();
}

void _removalTests() {
  test('several entries go at once and the places of the others close '
      'up', () async {
    final sessionId = await _session(['a', 'b', 'c']);
    final added = await _repo.prependManualItems(sessionId, ['x', 'y', 'z']);
    final last = await _repo.appendManualItems(sessionId, ['x', 'y']);
    final main = await _repo.getCanonicalItemIds(sessionId);
    expect(await _stored(sessionId), [
      ...['0 a main 0', '1 b main 1', '2 c main 2'],
      ...['3 x manual 0', '4 y manual 1', '5 z manual 2'],
      ...['6 x manual 3', '7 y manual 4'],
    ]);

    await _repo.removeItems(sessionId, [last[0], main[1], added[2], added[0]]);
    expect(await _stored(sessionId), [
      ...['0 a main 0', '1 c main 1'],
      ...['2 y manual 0', '3 y manual 1'],
    ]);
  });

  test('entries that are gone and entries of another queue are '
      'skipped', () async {
    final other = await _session(['a', 'b']);
    final sessionId = await _session(['c']);
    final added = await _repo.prependManualItems(sessionId, ['x', 'y']);
    await _repo.removeItem(sessionId, added[0]);

    await _repo.removeItems(sessionId, [
      added[0],
      (await _repo.getCanonicalItemIds(other)).first,
      added[1],
    ]);
    expect(await _stored(sessionId), ['0 c main 0']);
    expect(await _stored(other), ['0 a main 0', '1 b main 1']);
  });
}

void _failureTests() {
  test('a failure on the second of three entries leaves all three', () async {
    final sessionId = await _session(['a', 'b']);
    final added = await _repo.prependManualItems(sessionId, ['x', 'y', 'z']);
    final before = await _stored(sessionId);
    await _db.customStatement(
      'CREATE TRIGGER refuse_removal BEFORE DELETE ON queue_session_items '
      "WHEN OLD.item_id = ${added[1]} BEGIN SELECT RAISE(ABORT, 'no'); END",
    );

    await expectLater(
      _repo.removeItems(sessionId, added),
      throwsA(predicate((error) => '$error'.contains('no'))),
    );
    expect(await _stored(sessionId), before);
  });
}
