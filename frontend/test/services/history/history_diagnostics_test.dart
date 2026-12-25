// History diagnostics.
//  * historyDiagnosticsProvider: live pending/quarantined counts plus the
//    sync status (last error, waiting for server support, restored server)
//    and blocked conflicts paired with this device's payload.
//  * Retry clears rejected/oversized quarantine (never conflicts) and asks
//    for a pass now; "Keep server version" resolves through the repository
//    with the verified token, then asks for a pass.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/history_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/repositories/sync_cursor_store.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/history/history_sync_service.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/library_seed.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

class _RecordingRunner extends SingleFlightRunner {
  _RecordingRunner()
    : super(
        name: 'r',
        pass: (_) async => const PassDone(),
        backoff: BackoffSchedule(),
      );
  final requests = <(String, bool)>[];
  @override
  void request(String reason, {bool bypassBackoff = false}) =>
      requests.add((reason, bypassBackoff));
}

class _GatedPayloadRepository extends HistoryRepository {
  _GatedPayloadRepository(super.db);
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  Future<HistoryEventPayload?> localPayload(String uuid) async {
    final payload = await super.localPayload(uuid);
    if (!entered.isCompleted) entered.complete();
    await release.future;
    return payload;
  }
}

/// The scope's API client: reset in setUp to one that fails every request;
/// a test that needs answers installs its own.
late ApiClient api;

class _StatusService extends HistorySyncService {
  _StatusService(AppDatabase db)
    : super(
        repository: HistoryRepository(db),
        api: HistoryApi(api: api),
        cursors: SyncCursorStore(db),
        verifiedToken: () => null,
        isOffline: () => true,
        supportsHistory: () async => false,
      );
  final current = ValueNotifier(const HistorySyncStatus());
  @override
  ValueListenable<HistorySyncStatus> get status => current;
}

HistoryEventPayload _event(String uuid, {double seconds = 30.5}) =>
    HistoryEventPayload(
      eventUuid: uuid,
      kind: 'play',
      entityType: 'track',
      entityRef: 't-1',
      occurredAt: 1000,
      secondsPlayed: seconds,
    );

void main() {
  late AppDatabase db;
  late String token;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    api = testApiClient(
      '',
      MockClient((_) async => throw StateError('no client installed')),
    );
    db = testDatabase();
    token = await seedTestBinding(db);
  });

  ProviderContainer scope({SingleFlightRunner? runner, bool supported = true}) {
    return testContainer(
      db: db,
      api: api,
      overrides: [
        autoVerifiedGateOverride(),
        if (runner != null) historyRunnerProvider.overrideWithValue(runner),
        appInfoProvider.overrideWith(
          (ref) async => AppInfo(
            features: FeatureBlocks(
              history: supported ? const HistoryFeature(version: 1) : null,
            ),
          ),
        ),
      ],
    );
  }

  Future<HistoryDiagnostics> next(
    ProviderContainer c,
    bool Function(HistoryDiagnostics) until,
  ) async {
    for (var i = 0; i < 50; i++) {
      final v = c.read(historyDiagnosticsProvider).value;
      if (v != null && until(v)) return v;
      await pumpEventQueue();
    }
    fail(
      'diagnostics never matched; last ${c.read(historyDiagnosticsProvider)}',
    );
  }

  test('counts are live', () async {
    final c = scope(runner: _RecordingRunner());
    c.listen(historyDiagnosticsProvider, (_, _) {});
    await next(c, (d) => d.pending == 0 && d.quarantined == 0);
    final repo = c.read(historyRepositoryProvider);
    await repo.insertLocal(token, _event('a'));
    await repo.insertLocal(token, _event('b'));
    await next(c, (d) => d.pending == 2);
    await repo.recordFailure(token, 'b', reason: 'rejected');
    final d = await next(c, (d) => d.quarantined == 1);
    expect(d.pending, 1);
  });

  test('frozen listens and the last listen error are shown', () async {
    final c = scope(runner: _RecordingRunner());
    c.listen(historyDiagnosticsProvider, (_, _) {});
    await next(c, (d) => d.frozenListens == 0 && d.listenError == null);
    final repo = c.read(historyRepositoryProvider);
    await repo.checkpointDraft(
      token,
      const ListenDraft(
        listenUuid: '55555555-5555-4555-8555-555555555555',
        queueSessionId: 1,
        queueItemId: 1,
        trackUuid: 't-1',
        startedAt: 1000,
        durationSeconds: null,
        accumulatedMicros: 2000000,
        lastCheckpointAt: 3000,
      ),
    );
    await pumpEventQueue();
    expect(
      c.read(historyDiagnosticsProvider).value?.frozenListens,
      0,
      reason: 'a listen in progress is not waiting to be saved',
    );
    await repo.freezeDraft(
      token,
      '55555555-5555-4555-8555-555555555555',
      _event('55555555-5555-4555-8555-555555555555', seconds: 2),
    );
    await next(c, (d) => d.frozenListens == 1);
    c.read(listenRecordingErrorProvider).value = 'Bad state: disk full';
    final d = await next(c, (d) => d.listenError != null);
    expect(d.listenError, 'Bad state: disk full');
    expect(d.frozenListens, 1);
  });

  for (final disposeWhilePending in [false, true]) {
    test('late conflict lookup cannot publish after '
        '${disposeWhilePending ? 'dispose' : 'resolution'}', () async {
      final repository = _GatedPayloadRepository(db);
      await repository.insertLocal(token, _event('mine'));
      final service = _StatusService(db);
      // This case disposes the scope itself while a lookup is held.
      final c = testContainer(
        disposeAtEnd: false,
        overrides: [
          historyRepositoryProvider.overrideWithValue(repository),
          historySyncServiceProvider.overrideWithValue(service),
        ],
      );
      addTearDown(c.dispose);
      addTearDown(service.current.dispose);
      final seen = <HistoryDiagnostics>[];
      c.listen(historyDiagnosticsProvider, (_, value) {
        if (value.value != null) seen.add(value.value!);
      });
      await next(c, (d) => d.pending == 1);
      service.current.value = HistorySyncStatus(
        blockedConflicts: [
          HistoryServerEvent(
            payload: _event('mine', seconds: 99),
            revision: 5,
            receivedAt: 7,
          ),
        ],
      );
      await repository.entered.future;
      if (disposeWhilePending) {
        c.dispose();
      } else {
        service.current.value = const HistorySyncStatus(lastError: 'resolved');
        await next(c, (d) => d.lastError == 'resolved');
      }
      final beforeRelease = seen.length;
      repository.release.complete();
      await pumpEventQueue();
      expect(
        seen.length,
        beforeRelease,
        reason: 'stale lookup must not publish',
      );
      expect(seen.every((d) => d.conflicts.isEmpty), isTrue);
    });
  }

  // A conflict card names its track the way a person knows it (title and artist
  // from this device's catalog), else Unknown track; never by the track's
  // reference.
  test("a conflict's track is named from the local catalog", () async {
    await seedLibrary(db, const [
      SeedTrack(uuid: 't-1', title: 'Aria', artistId: 1, artist: 'Artist 01'),
    ]);
    final repository = HistoryRepository(db);
    await repository.insertLocal(token, _event('mine'));
    await repository.insertLocal(
      token,
      HistoryEventPayload(
        eventUuid: 'gone',
        kind: 'play',
        entityType: 'track',
        entityRef: 't-gone',
        occurredAt: 1000,
        secondsPlayed: 3,
      ),
    );
    final service = _StatusService(db);
    final c = testContainer(
      db: db,
      overrides: [
        historyRepositoryProvider.overrideWithValue(repository),
        historySyncServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(service.current.dispose);
    c.listen(historyDiagnosticsProvider, (_, _) {});
    await next(c, (d) => d.pending == 2);
    service.current.value = HistorySyncStatus(
      blockedConflicts: [
        HistoryServerEvent(
          payload: _event('mine', seconds: 99),
          revision: 5,
          receivedAt: 7,
        ),
        HistoryServerEvent(
          payload: HistoryEventPayload(
            eventUuid: 'gone',
            kind: 'play',
            entityType: 'track',
            entityRef: 't-gone',
            occurredAt: 1000,
            secondsPlayed: 4,
          ),
          revision: 6,
          receivedAt: 8,
        ),
      ],
    );
    final d = await next(c, (d) => d.conflicts.length == 2);
    expect(d.trackNames['t-1'], 'Aria — Artist 01');
    expect(d.trackNames['t-gone'], anyOf(isNull, 'Unknown track'));
    expect(d.trackNames.values, isNot(contains('t-gone')));
  });

  test('a conflict is over once the server\'s version was kept, before the '
      'next pull', () async {
    final repository = HistoryRepository(db);
    await repository.insertLocal(token, _event('mine'));
    final service = _StatusService(db);
    final c = testContainer(
      db: db,
      overrides: [
        historyRepositoryProvider.overrideWithValue(repository),
        historySyncServiceProvider.overrideWithValue(service),
      ],
    );
    addTearDown(service.current.dispose);
    c.listen(historyDiagnosticsProvider, (_, _) {});
    final server = HistoryServerEvent(
      payload: _event('mine', seconds: 99),
      revision: 5,
      receivedAt: 7,
    );
    service.current.value = HistorySyncStatus(blockedConflicts: [server]);
    await next(c, (d) => d.conflicts.length == 1);

    await repository.keepServerVersion(token, server);
    final d = await next(c, (d) => d.conflicts.isEmpty);
    expect(d.summary, 'Up to date');
  });

  test('the sync status flows through (waiting for server support)', () async {
    final c = scope(supported: false);
    c.listen(historyDiagnosticsProvider, (_, _) {});
    await c.read(appInfoProvider.future);
    await c.read(serverBindingGateProvider).awaitVerified();
    await c.read(historySyncServiceProvider).runPass({'test'});
    final d = await next(c, (d) => d.waitingForServerSupport);
    expect(d.serverRegressed, isFalse);
  });

  test('a blocked conflict pairs the local and server payloads', () async {
    api = testApiClient(
      'http://test',
      MockClient((req) async {
        if (req.method == 'POST') {
          return http.Response(
            jsonEncode({'acknowledged': <dynamic>[]}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode({
            'events': [
              {
                'event_uuid': 'mine',
                'revision': 5,
                'kind': 'play',
                'entity_type': 'track',
                'entity_ref': 't-1',
                'occurred_at': 1000,
                'seconds_played': 99.0,
                'track_length': null,
                'received_at': 7,
              },
            ],
            'nextCursor': null,
            'latestRevision': 5,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    final c = scope();
    c.listen(historyDiagnosticsProvider, (_, _) {});
    await c.read(appInfoProvider.future);
    await c.read(serverBindingGateProvider).awaitVerified();
    await c.read(historyRepositoryProvider).insertLocal(token, _event('mine'));
    await c.read(historySyncServiceProvider).runPass({'test'});
    final d = await next(c, (d) => d.conflicts.isNotEmpty);
    final pair = d.conflicts.single;
    expect(pair.local.secondsPlayed, 30.5);
    expect(pair.server.payload.secondsPlayed, 99.0);
    expect(pair.server.revision, 5);
  });

  test(
    'Retry clears rejected/oversized quarantine, keeps conflicts, runs now',
    () async {
      final runner = _RecordingRunner();
      final c = scope(runner: runner);
      final repo = c.read(historyRepositoryProvider);
      for (final (id, reason) in [
        ('r', 'rejected'),
        ('o', 'oversized'),
        ('c', 'conflict'),
      ]) {
        await repo.insertLocal(token, _event(id));
        await repo.recordFailure(token, id, reason: reason);
      }
      await c.read(historyDiagnosticsActionsProvider).retry();
      final left = await db
          .customSelect('SELECT event_uuid FROM history_sync_failures')
          .get();
      expect(left.map((r) => r.read<String>('event_uuid')), ['c']);
      expect(runner.requests, [('retry', true)]);
    },
  );

  test('Keep server version resolves the conflict, then runs a pass', () async {
    final runner = _RecordingRunner();
    final c = scope(runner: runner);
    await c.read(serverBindingGateProvider).awaitVerified();
    await c.read(historyRepositoryProvider).insertLocal(token, _event('mine'));
    final server = HistoryServerEvent(
      payload: _event('mine', seconds: 99),
      revision: 5,
      receivedAt: 7,
    );
    await c.read(historyDiagnosticsActionsProvider).keepServerVersion(server);
    final row = await db
        .customSelect(
          "SELECT seconds_played, pending_upload "
          "FROM history_events WHERE event_uuid='mine'",
        )
        .getSingle();
    expect(row.data, {'seconds_played': 99.0, 'pending_upload': 0});
    expect(runner.requests, [('keepServerVersion', true)]);
  });
}
