// A busy server database (503 `database_busy`) is a transient history failure
// whose next pass waits the larger of the server's `retry_after_s` and the
// backoff's next delay, then resumes and succeeds.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/repositories/sync_cursor_store.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/history/history_sync_service.dart';

import '../../helpers/fake_history_api.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';

class _FakeTimer implements Timer {
  bool _active = true;
  @override
  void cancel() => _active = false;
  @override
  bool get isActive => _active;
  @override
  int get tick => 0;
}

ApiException _busy(int retryAfterSeconds) => ApiException(
  503,
  jsonEncode({
    'detail': {
      'error': databaseBusyCode,
      'message': 'The server is busy. Try again in a moment.',
      'retryable': true,
      'retry_after_s': retryAfterSeconds,
    },
  }),
);

void main() {
  late AppDatabase db;
  late String token;
  late HistoryRepository repo;
  late SyncCursorStore cursors;
  final delays = <Duration>[];
  final fires = <void Function()>[];

  setUp(() async {
    db = testDatabase();
    token = await seedTestBinding(db);
    repo = HistoryRepository(db);
    cursors = SyncCursorStore(db);
    delays.clear();
    fires.clear();
  });

  // The server's successful answers: every posted event acknowledged, and an
  // empty page with no further cursor.
  Future<Object?> acknowledgeAll(HistoryUploadBatch b) async => b.eventUuids;
  Future<HistoryPage> emptyPage(int after, int limit) async =>
      const HistoryPage(events: [], nextCursor: null, latestRevision: 0);

  // The runner over [api]. Its quiesce is registered after the database's
  // close, so it runs first.
  SingleFlightRunner runnerFor(FakeHistoryApi api) {
    final service = HistorySyncService(
      repository: repo,
      api: api,
      cursors: cursors,
      verifiedToken: () => token,
      isOffline: () => false,
      supportsHistory: () async => true,
    );
    final runner = SingleFlightRunner(
      name: 'history',
      pass: service.runPass,
      backoff: BackoffSchedule(jitter: 0),
      timer: (delay, fire) {
        delays.add(delay);
        fires.add(fire);
        return _FakeTimer();
      },
    );
    addTearDown(runner.quiesce);
    return runner;
  }

  Future<void> insertEvent(String uuid) => repo.insertLocal(
    token,
    HistoryEventPayload(
      eventUuid: uuid,
      kind: 'play',
      entityType: 'track',
      entityRef: 't-1',
      occurredAt: 1000,
      secondsPlayed: 30.5,
    ),
  );

  Future<int> pendingCount() async =>
      (await db
              .customSelect(
                'SELECT COUNT(*) AS n FROM history_events '
                'WHERE pending_upload = 1',
              )
              .getSingle())
          .read<int>('n');

  group('an upload meeting database_busy', () {
    test(
      'a 1 s answer does not bring the next pass earlier than the backoff',
      () async {
        await insertEvent('a');
        final runner = runnerFor(
          FakeHistoryApi(
            onPost: (_) async => throw _busy(1),
            onChanges: emptyPage,
          ),
        );
        runner.request('timer');
        await runner.whenIdle();
        expect(delays, hasLength(1));
        expect(delays.single, greaterThanOrEqualTo(const Duration(seconds: 1)));
        expect(delays.single, BackoffSchedule.defaultSteps.first);
      },
    );

    test('a 30 s answer delays the next pass to 30 s', () async {
      await insertEvent('a');
      final runner = runnerFor(
        FakeHistoryApi(
          onPost: (_) async => throw _busy(30),
          onChanges: emptyPage,
        ),
      );
      runner.request('timer');
      await runner.whenIdle();
      expect(delays, [const Duration(seconds: 30)]);
    });

    test('the pass after the wait runs and succeeds', () async {
      await insertEvent('a');
      var busy = true;
      final api = FakeHistoryApi(
        onPost: (b) async => busy ? throw _busy(30) : acknowledgeAll(b),
        onChanges: emptyPage,
      );
      final runner = runnerFor(api);
      runner.request('timer');
      await runner.whenIdle();
      expect(delays, [const Duration(seconds: 30)]);
      expect(await pendingCount(), 1);

      busy = false;
      fires.single();
      await runner.whenIdle();
      expect(api.posts, hasLength(2));
      expect(await pendingCount(), 0);
      expect(delays, hasLength(1), reason: 'no further retry is scheduled');
    });
  });

  group('a pull meeting database_busy', () {
    test(
      'a 30 s answer delays the next pass to 30 s, then it resumes',
      () async {
        var busy = true;
        final api = FakeHistoryApi(
          onPost: acknowledgeAll,
          onChanges: (after, limit) async =>
              busy ? throw _busy(30) : emptyPage(after, limit),
        );
        final runner = runnerFor(api);
        runner.request('timer');
        await runner.whenIdle();
        expect(delays, [const Duration(seconds: 30)]);

        busy = false;
        fires.single();
        await runner.whenIdle();
        expect(api.changeRequests, hasLength(2));
        expect(delays, hasLength(1));
      },
    );

    test(
      'a 1 s answer does not bring the next pass earlier than the backoff',
      () async {
        final runner = runnerFor(
          FakeHistoryApi(
            onPost: acknowledgeAll,
            onChanges: (_, _) async => throw _busy(1),
          ),
        );
        runner.request('timer');
        await runner.whenIdle();
        expect(delays.single, BackoffSchedule.defaultSteps.first);
      },
    );
  });
}
