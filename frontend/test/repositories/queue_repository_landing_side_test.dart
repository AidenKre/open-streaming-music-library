import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/queue_repository.dart';

import '../helpers/library_fixture.dart';
import '../helpers/queue_fixtures.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';

void main() {
  late AppDatabase db;
  late QueueRepository repo;

  setUp(() async {
    db = testDatabase();
    await seedTestBinding(db); // queue writes are fenced
    repo = QueueRepository(db);
    await LibraryFixture(db).insertSingles(['a', 'b', 'c']);
  });

  test('the latest removal says on which side of it the current entry '
      'is', () async {
    final id = await repo.createSessionFromExplicitList(
      sourceType: 'search',
      trackUuids: const ['a', 'b', 'c'],
      currentIndex: 2,
    );
    Future<(String?, bool)> current() async {
      final stored = (await repo.getSessionSnapshot(id))!;
      return (stored.currentItem?.uuidId, stored.isBeforeRemoved);
    }

    expect(await current(), ('c', false));

    await repo.removeTracksAsSyncDoes(const ['c']);
    expect(await current(), ('b', true));

    final first = (await repo.getPlaybackEntries(id)).first;
    await repo.updatePlaybackCursor(
      sessionId: id,
      currentItemId: first.itemId,
      positionMs: 0,
    );
    await repo.removeTracksAsSyncDoes(const ['a']);
    expect(await current(), ('b', false));
  });
}
