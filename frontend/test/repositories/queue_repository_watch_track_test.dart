import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/queue_repository.dart';

import '../helpers/library_fixture.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';

void main() {
  _watchTests();
}

void _watchTests() {
  test('an entry is given now and after each change of its own track, and null '
      'once it is gone', () async {
    final db = testDatabase();
    await seedTestBinding(db);
    await LibraryFixture(db).insertSingles(['b', 'a']);
    final repo = QueueRepository(db);
    final sessionId = await repo.createSessionFromExplicitList(
      sourceType: 'search',
      trackUuids: ['b', 'a'],
    );
    final itemId = (await repo.getPlaybackEntries(sessionId)).last.itemId;
    Future<void> rename(String uuid, String title) =>
        (db.update(db.trackmetadata)..where((t) => t.uuidId.equals(uuid)))
            .write(TrackmetadataCompanion(title: Value(title)));

    final titles = StreamIterator(
      repo
          .watchTrackForItem(sessionId, itemId)
          .map((entry) => entry?.track.title),
    );
    addTearDown(titles.cancel);
    Future<String?> next() async {
      expect(await titles.moveNext(), isTrue);
      return titles.current;
    }

    expect(await next(), 'Track a');
    await rename('b', 'Another');
    await pumpEventQueue();
    await rename('a', 'Two');
    expect(await next(), 'Two');
    await repo.removeItem(sessionId, itemId);
    expect(await next(), isNull);
  });
}
