// A server that was put back to an older copy lacks the listens it took since.
// This device sends all of its own again, so that a reset loses none.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/repositories/sync_cursor_store.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/history/history_sync_service.dart';
import 'package:frontend/services/local_reset_service.dart';

import '../../helpers/fake_history_api.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

void main() {
  _sendAgainTests();
  _putBackTests();
  _unreadListenTests();
  _failureTests();
  _lossTests();
}

/// A history server whose database can be copied and put back. Without
/// [sendsMarks] it can tell a restore only by its newest revision.
class _Server {
  _Server({this.sendsMarks = true});

  final bool sendsMarks;
  var _stored = <HistoryServerEvent>[];
  var _runs = ['run-1'];
  var _starts = 1;

  /// What the next posts throw, in order; null: the post is taken.
  final failures = <Exception?>[];

  /// Posts are taken, but no page can be read.
  bool cannotBeRead = false;

  late final api = FakeHistoryApi(onPost: _take, onChanges: _answer);

  List<String> get listens => [for (final e in _stored) e.payload.eventUuid];

  void restart() => _runs = [..._runs, 'run-${++_starts}'];

  /// Copies the database, and returns what puts the copy back.
  void Function() backUp() {
    final (stored, runs) = ([..._stored], _runs);
    return () {
      _stored = stored;
      _runs = runs;
      restart();
    };
  }

  Future<Object?> _take(HistoryUploadBatch batch) async {
    final failure = failures.isEmpty ? null : failures.removeAt(0);
    if (failure != null) throw failure;
    final known = listens.toSet();
    for (final event in batch.events) {
      if (known.contains(event.eventUuid)) continue;
      _stored.add(
        HistoryServerEvent(
          payload: event,
          revision: _stored.length + 1,
          receivedAt: 9,
        ),
      );
    }
    return batch.eventUuids;
  }

  Future<HistoryPage> _answer(int after, int limit) async {
    if (cannotBeRead) throw NetworkException('down', attemptsMade: 1);
    final mark = api.startMarks.last;
    final isRestored = mark != null && !_runs.contains(mark);
    final events = [
      if (!isRestored)
        for (final e in _stored)
          if (e.revision > after) e,
    ];
    return HistoryPage(
      events: events.take(limit).toList(),
      nextCursor: events.length > limit ? events[limit - 1].revision : null,
      latestRevision: _stored.length,
      startMark: sendsMarks ? _runs.last : null,
      isRestored: isRestored,
    );
  }
}

/// A signed-in device that syncs its listens with [server].
class _Device {
  _Device._(this.db, this._token, _Server server, int batchesPerPass)
    : _repository = HistoryRepository(db),
      cursors = SyncCursorStore(db) {
    service = HistorySyncService(
      repository: _repository,
      api: server.api,
      cursors: cursors,
      verifiedToken: () => _token,
      isOffline: () => false,
      supportsHistory: () async => true,
      maxBatchesPerPass: batchesPerPass,
    );
  }

  static Future<_Device> open(_Server server, {int batchesPerPass = 10}) async {
    final db = testDatabase();
    return _Device._(db, await seedTestBinding(db), server, batchesPerPass);
  }

  final AppDatabase db;
  final String _token;
  final HistoryRepository _repository;
  final SyncCursorStore cursors;
  late final HistorySyncService service;

  bool get saysRestored => service.status.value.serverRegressed;

  Future<void> listen(String uuid) =>
      _repository.insertLocal(_token, _play(uuid));

  /// The server takes [uuid], and nothing is read back.
  Future<void> sendUnread(String uuid) async {
    await listen(uuid);
    await _repository.applyAck(_token, [uuid], [uuid]);
  }

  /// Applies a page with [uuid] at [revision]; returns whether a listen then
  /// waits to be sent again.
  Future<bool> read(
    String uuid, {
    required int after,
    required int revision,
    required bool isLast,
  }) => _repository.applyPage(
    _token,
    requestedAfter: after,
    page: HistoryPage(
      events: [
        HistoryServerEvent(
          payload: _play(uuid),
          revision: revision,
          receivedAt: 9,
        ),
      ],
      nextCursor: isLast ? null : revision,
      latestRevision: 2,
    ),
  );

  /// One pass, and those it asks for.
  Future<void> sync() async {
    for (var pass = 0; pass < 10; pass++) {
      if (await service.runPass({'poll'}) is! PassMoreWork) return;
    }
    fail('Every pass asks for another one.');
  }

  Future<Set<String>> listens() async => {
    for (final event in await db.select(db.historyEvents).get())
      event.eventUuid,
  };

  Future<int> waiting() async => (await _repository.counts()).pending;
}

HistoryEventPayload _play(String uuid) => HistoryEventPayload(
  eventUuid: uuid,
  kind: 'play',
  entityType: 'track',
  entityRef: 't-1',
  occurredAt: 1000,
  secondsPlayed: 30.5,
);

void _unreadListenTests() {
  group('a listen that the server took and was not read back', () {
    test('is sent again when an older copy is put back, without the ones '
        'that were read', () async {
      final server = _Server();
      final device = await _Device.open(server);
      await device.listen('c');
      await device.sync();
      final putBack = server.backUp();
      server.cannotBeRead = true;
      await device.listen('b');
      await device.listen('a');
      await device.sync();
      expect(await device.waiting(), 0);
      putBack();
      server.cannotBeRead = false;

      await device.sync();

      expect(server.listens, ['c', 'b', 'a']);
      expect(server.api.postedUuids, [
        ['c'],
        ['b', 'a'],
        ['b', 'a'],
      ]);
      expect(device.saysRestored, isFalse);
      expect(await device.waiting(), 0);
    });

    test('waits for upload again only once the last page lacks it', () async {
      final device = await _Device.open(_Server());
      for (final uuid in ['c', 'b', 'a']) {
        await device.sendUnread(uuid);
      }

      expect(
        await device.read('c', after: 0, revision: 1, isLast: false),
        isFalse,
      );
      expect(await device.waiting(), 0);

      expect(
        await device.read('b', after: 1, revision: 2, isLast: true),
        isTrue,
      );
      expect(await device.waiting(), 1);
    });
  });
}

void _sendAgainTests() {
  test('listens that the server lost are sent again once, and are all there '
      'for the device after its reset', () async {
    final server = _Server();
    final device = await _Device.open(server);
    await device.listen('c');
    await device.sync();
    final putBack = server.backUp();
    server.restart();
    await device.listen('b');
    await device.listen('a');
    await device.sync();
    putBack();
    expect(server.listens, ['c']);

    for (var poll = 0; poll < 3; poll++) {
      await device.sync();
      expect(device.saysRestored, isTrue);
    }

    expect(server.listens, ['c', 'b', 'a']);
    expect(server.api.postedUuids, [
      ['c'],
      ['b', 'a'],
      ['c', 'b', 'a'],
    ]);
    // The mark stays, so that the server goes on saying that it was restored.
    expect(await device.cursors.place(SyncStream.history), (
      value: 0,
      startMark: 'run-2',
    ));
    final afterReset = await _Device.open(server);
    await afterReset.sync();
    expect(await afterReset.listens(), {'a', 'b', 'c'});
  });

  test('a restore seen only by the newest revision is repaired, though the '
      'server gives out the same revisions again', () async {
    final server = _Server(sendsMarks: false);
    final device = await _Device.open(server);
    await device.listen('a');
    await device.sync();
    final putBack = server.backUp();
    await device.listen('b');
    await device.listen('c');
    await device.sync();
    putBack();
    final other = await _Device.open(server);
    await other.listen('d');
    await other.sync();

    await device.sync();

    expect(server.listens, ['a', 'd', 'b', 'c']);
    expect(await device.listens(), {'a', 'b', 'c', 'd'});
    expect(device.saysRestored, isFalse);
    expect(await device.cursors.read(SyncStream.history), 4);
  });
}

void _putBackTests() {
  test('listens that only a wrong older copy took reach the right one, '
      'put back after it', () async {
    final server = _Server();
    final device = await _Device.open(server);
    await device.listen('a');
    await device.sync();
    final putBackWrong = server.backUp();
    server.restart();
    await device.listen('b');
    await device.sync();
    final putBackRight = server.backUp();
    putBackWrong();
    await device.listen('c');
    await device.sync();
    putBackRight();
    expect(server.listens, ['a', 'b']);

    await device.sync();

    expect(server.listens, ['a', 'b', 'c']);
    expect(device.saysRestored, isFalse);
    expect(await device.waiting(), 0);
  });

  test('uploads and pulls send each listen once', () async {
    final server = _Server();
    final device = await _Device.open(server);
    for (final uuid in ['a', 'b']) {
      await device.listen(uuid);
      await device.sync();
      await device.sync();
    }

    expect(server.api.postedUuids, [
      ['a'],
      ['b'],
    ]);
  });
}

void _failureTests() {
  test('every listen reaches the restored server once, through failed posts, '
      'a restart and a listen that comes meanwhile', () async {
    final server = _Server();
    final device = await _Device.open(server, batchesPerPass: 1);
    final putBack = server.backUp();
    server.restart();
    for (var i = 0; i < 401; i++) {
      await device.listen('listen-$i');
    }
    await device.sync();
    putBack();
    final before = server.api.posts.length;
    final down = NetworkException('down', attemptsMade: 1);
    server.failures.addAll([down, null, down, down, null, null]);

    // Notices the restore; then a pass for each answer above.
    await device.service.runPass({'poll'});
    expect(await device.waiting(), 401);
    final steps = <(Future<void> Function()?, int)>[
      (null, 401),
      (null, 201),
      (() async => server.restart(), 201),
      (() => device.listen('late'), 202),
      (null, 2),
      (null, 0),
    ];
    for (final (event, waiting) in steps) {
      await event?.call();
      await device.service.runPass({'poll'});
      expect(await device.waiting(), waiting);
    }

    await device.sync();
    expect(server.api.posts, hasLength(before + 6));
    expect(server.listens, hasLength(402));
    expect(server.listens.toSet(), await device.listens());
  });
}

void _lossTests() {
  test('the question before the reset counts the listens that the restored '
      'server may not have, until they are sent', () async {
    final server = _Server();
    final device = await _Device.open(server);
    final putBack = server.backUp();
    server.restart();
    await device.listen('a');
    await device.listen('b');
    await device.sync();
    final reset = testContainer(db: device.db).read(localResetServiceProvider);
    expect(await reset.pendingLossSummaries(), isEmpty);

    putBack();
    server.failures.add(NetworkException('down', attemptsMade: 1));
    await device.sync();
    expect(await reset.pendingLossSummaries(), [
      '2 history events that the restored server may not have',
    ]);

    await device.sync();
    expect(await reset.pendingLossSummaries(), isEmpty);

    await device.listen('c');
    expect(await reset.pendingLossSummaries(), [
      '1 history event that the restored server may not have',
    ]);
  });
}
