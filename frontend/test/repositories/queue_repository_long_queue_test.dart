// What a long queue costs to write.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/queue_repository.dart';

import '../helpers/fixed_random.dart';
import '../helpers/library_fixture.dart';
import '../helpers/query_probes.dart';
import '../helpers/queue_fixtures.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';

void main() {
  _newQueueTests();
  _orderTests();
  _addedTests();
}

final _manyTracks = [for (var i = 0; i < 5000; i++) 't$i'];

class _Store {
  _Store._(this.db, this._log);

  static Future<_Store> create() async {
    final log = StatementLog();
    final db = testDatabase(interceptor: log);
    await seedTestBinding(db);
    // Only the entry a queue starts at needs its metadata.
    await LibraryFixture(db).insertSingles(['a', 'b', 'c', 't1']);
    await db.customStatement(
      'INSERT OR IGNORE INTO tracks '
      '(uuid_id, created_at, last_updated, revision) '
      'SELECT value, 0, 0, 0 FROM json_each(?)',
      [jsonEncode(_manyTracks)],
    );
    log.statements.clear();
    return _Store._(db, log);
  }

  final AppDatabase db;
  final StatementLog _log;
  late final repo = QueueRepository(db, random: FixedRandom(0));

  /// How many INSERTs and SELECTs were run since the last call.
  ({int inserts, int selects}) takeCounts() {
    int count(String verb) => _log.countMatching((sql) => sql.startsWith(verb));
    final counts = (inserts: count('INSERT'), selects: count('SELECT'));
    _log.statements.clear();
    return counts;
  }

  /// A queue of [uuids] that starts at the second one.
  Future<int> start(
    List<String> uuids, {
    bool shuffle = false,
    List<int>? playOrder,
  }) => repo.createSessionFromExplicitList(
    sourceType: 'search',
    trackUuids: uuids,
    currentIndex: 1,
    shuffleEnabled: shuffle,
    playOrder: playOrder,
  );

  /// The queue in play order: each track with its place in the list.
  Future<List<(String, int)>> order(int sessionId) async => [
    for (final e in await repo.getPlaybackEntries(sessionId))
      (e.uuidId, e.canonicalPosition),
  ];

  /// The tracks by their places in the list.
  Future<List<String>> listed(int sessionId) async {
    final items = await (db.select(
      db.queueSessionItems,
    )..where((i) => i.sessionId.equals(sessionId))).get();
    return [
      for (final item in items..sort((a, b) => a.position - b.position))
        item.uuidId,
    ];
  }
}

void _newQueueTests() {
  for (final (name, shuffle, small, large, order) in [
    ('a list', false, null, null, [('b', 0), ('a', 1), ('b', 2), ('c', 3)]),
    (
      'a list with shuffle on',
      true,
      null,
      null,
      [('b', 0), ('a', 1), ('c', 3), ('b', 2)],
    ),
    (
      'a list in a given order',
      true,
      const [3, 0, 2, 1],
      [for (var i = 4999; i >= 0; i--) i],
      [('c', 3), ('b', 0), ('b', 2), ('a', 1)],
    ),
  ]) {
    test('$name of 5,000 tracks is written with as many statements as one of '
        'four, and a track that is in it twice keeps both places', () async {
      final store = await _Store.create();
      final four = await store.start(
        ['b', 'a', 'b', 'c'],
        shuffle: shuffle,
        playOrder: small,
      );
      final statements = store.takeCounts();
      expect(await store.order(four), order);

      final many = await store.start(
        _manyTracks,
        shuffle: shuffle,
        playOrder: large,
      );
      expect(store.takeCounts(), statements);
      expect(await store.listed(many), _manyTracks);
      expect(
        (await store.repo.itemIdsInPlayOrder(many)).toSet(),
        hasLength(5000),
      );
    });
  }
}

void _orderTests() {
  test(
    'a new play order of 5,000 entries is written in one statement',
    () async {
      final store = await _Store.create();
      final sessionId = await store.start(_manyTracks);
      final listed = await store.repo.itemIdsInPlayOrder(sessionId);
      store.takeCounts();

      final backwards = listed.reversed.toList();
      await store.repo.replacePlayOrder(sessionId, backwards);
      expect(store.takeCounts().inserts, 1);
      expect(await store.repo.itemIdsInPlayOrder(sessionId), backwards);
    },
  );
}

void _addedTests() {
  test('5,000 tracks added by hand are written with as many statements as '
      'two, before or behind the others', () async {
    final store = await _Store.create();
    final sessionId = await store.start(['a', 'b']);
    store.takeCounts();
    await store.repo.appendManualItems(sessionId, ['c', 'a']);
    final appended = store.takeCounts();
    await store.repo.appendManualItems(sessionId, _manyTracks);
    expect(store.takeCounts(), appended);

    await store.repo.prependManualItems(sessionId, ['b', 'c']);
    final prepended = store.takeCounts();
    expect((await store.order(sessionId)).take(4), [
      ('a', 0),
      ('b', 1),
      ('c', 2),
      ('a', 3),
    ]);
    store.takeCounts();
    await store.repo.prependManualItems(sessionId, _manyTracks);
    expect(store.takeCounts(), prepended);
  });
}
