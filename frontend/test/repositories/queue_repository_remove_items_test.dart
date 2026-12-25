import 'dart:math';

import 'package:drift/drift.dart'
    show QueryExecutor, QueryInterceptor, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/queue_repository.dart';

import '../helpers/library_fixture.dart';
import '../helpers/queue_fixtures.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';

late AppDatabase _db;
late QueueRepository _repo;
late _UpdateRecorder _updates;

Future<int> _session(List<String> uuids) =>
    _repo.createSessionFromExplicitList(sourceType: 'test', trackUuids: uuids);

/// Each entry in play order: its track, its kind and its place among its kind.
Future<List<String>> _stored(int sessionId) async => [
  for (final e in await _repo.getPlaybackEntries(sessionId))
    '${e.playPosition} ${e.uuidId} ${e.queueType} ${e.canonicalPosition}',
];

/// The UPDATE statements that were run as text, and the most values that one
/// statement of any kind was given.
class _UpdateRecorder extends QueryInterceptor {
  final statements = <({String sql, List<Object?> args})>[];
  int mostValues = 0;

  void _count(List<Object?> args) => mostValues = max(mostValues, args.length);

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _count(args);
    return super.runSelect(executor, statement, args);
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _count(args);
    return super.runDelete(executor, statement, args);
  }

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    _count(args);
    if (statement.contains('UPDATE queue_session_')) {
      statements.add((sql: statement, args: [...args]));
    }
    return super.runCustom(executor, statement, args);
  }
}

/// How SQLite finds the rows of the queue tables for each recorded update.
Future<List<String>> _updatePlans() async => [
  for (final update in [..._updates.statements])
    for (final row
        in await _db
            .customSelect(
              'EXPLAIN QUERY PLAN ${update.sql}',
              variables: [for (final arg in update.args) Variable(arg)],
            )
            .get())
      if (row.read<String>('detail') case final step
          when step.contains(' queue_session_'))
        step,
];

void main() {
  setUp(() async {
    _updates = _UpdateRecorder();
    _db = testDatabase(interceptor: _updates);
    await seedTestBinding(_db);
    _repo = QueueRepository(_db);
    await LibraryFixture(_db).insertSingles(['a', 'b', 'c', 'x', 'y', 'z']);
  });

  _removalTests();
  _failureTests();
  _rewriteTests();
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
    await refuseQueueRemoval(_db, added[1]);

    await expectLater(
      _repo.removeItems(sessionId, added),
      throwsA(predicate((error) => '$error'.contains('refused'))),
    );
    expect(await _stored(sessionId), before);
  });
}

void _rewriteTests() {
  test('a removal rewrites only the entries behind it, in a queue of '
      '5,000', () async {
    final sessionId = await _session([
      for (var i = 0; i < 5000; i++) const ['a', 'b', 'c'][i % 3],
    ]);
    final before = await _repo.getPlayOrderItemIds(sessionId);
    final writes = await watchPlaceWrites(_db);
    _updates.statements.clear();

    await _repo.removeItem(sessionId, before.last);
    // Never the whole table for each entry that moves.
    final plans = await _updatePlans();
    expect(plans, isNotEmpty);
    expect(plans, everyElement(startsWith('SEARCH ')));
    expect(await writes.takeEntries(), isEmpty);

    await _repo.removeItem(sessionId, before[4990]);
    expect(await writes.takeEntries(), before.sublist(4991, 4999).toSet());

    final left = await _repo.getPlaybackEntries(sessionId);
    final places = [for (var i = 0; i < 4998; i++) i];
    expect([for (final e in left) e.playPosition], places);
    expect([for (final e in left) e.canonicalPosition], places);
    expect(
      [for (final e in left) e.itemId],
      [...before.take(4990), ...before.sublist(4991, 4999)],
    );
  });

  test('tracks that are deleted together leave the queue in statements that '
      'do not grow with their number', () async {
    final sessionId = await _session(['a', 'b', 'c', 'x']);
    await _repo.activateSession(sessionId);
    final before = await _repo.getPlaybackEntries(sessionId);
    await _repo.updatePlaybackCursor(
      sessionId: sessionId,
      currentItemId: before[1].itemId,
      positionMs: 5000,
    );
    _updates.mostValues = 0;

    // Most tracks that a sync deletes are in no queue.
    final removal = await _repo.removeTrackUuidsFromQueues([
      for (var i = 0; i < 1200; i++) 'elsewhere-$i',
      'b',
      'c',
    ]);

    expect(_updates.mostValues, lessThan(10));
    expect(removal.relandedSessionIds, {sessionId});
    expect(await _stored(sessionId), ['0 a main 0', '1 x main 1']);
    final session = await _repo.getSessionSnapshot(sessionId);
    expect(session!.currentItem!.uuidId, 'x');
  });

  test('over many removals from a shuffled queue with added tracks, the places '
      'have no gaps and nothing before the first removed entry is '
      'rewritten', () async {
    final sessionId = await _session([
      for (var i = 0; i < 40; i++) const ['a', 'b', 'c'][i % 3],
    ]);
    await _repo.appendManualItems(sessionId, ['x', 'y', 'z', 'x', 'y', 'z']);
    final random = Random(11);
    final order = await _repo.getPlayOrderItemIds(sessionId);
    await _repo.replacePlayOrder(sessionId, [...order]..shuffle(random));
    final writes = await watchPlaceWrites(_db);

    for (var step = 0; step < 15; step++) {
      final before = await _repo.getPlaybackEntries(sessionId);
      final gone = {
        for (var i = 0; i <= step % 3; i++)
          before[random.nextInt(before.length)].itemId,
      };
      await _repo.removeItems(sessionId, [...gone]);
      final reason = 'step $step';

      final after = await _repo.getPlaybackEntries(sessionId);
      expect(
        [for (final e in after) e.itemId],
        [
          for (final e in before)
            if (!gone.contains(e.itemId)) e.itemId,
        ],
        reason: reason,
      );
      expect(
        [for (final e in after) e.playPosition],
        [for (var i = 0; i < after.length; i++) i],
        reason: reason,
      );
      for (final type in const ['main', 'manual']) {
        final kind = after.where((e) => e.queueType == type).toList();
        expect(
          {for (final e in kind) e.canonicalPosition},
          {for (var i = 0; i < kind.length; i++) i},
          reason: '$reason, $type',
        );
      }
      final was = {for (final e in before) e.itemId: e};
      expect(await writes.takeEntries(), {
        for (final e in after)
          if (e.playPosition != was[e.itemId]!.playPosition ||
              e.canonicalPosition != was[e.itemId]!.canonicalPosition)
            e.itemId,
      }, reason: reason);
    }
  });
}
