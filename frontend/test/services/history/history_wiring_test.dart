// Wiring: the history runner reaches recovery, reset and the network.
//  * recovery member (after appInfo): requests a pass, recovery edges
//    bypass backoff, requiresBinding;
//  * reset: the history participant quiesces right after playback; its loss
//    line counts every unsent event;
//  * offline mode drives the poll; an end-to-end pass through the real
//    providers uploads a local event and clears it.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/history/history_sync_triggers.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';
import '../../helpers/test_offline.dart';
import '../../helpers/upload_manager_harness.dart';

class _RecordingRunner extends SingleFlightRunner {
  _RecordingRunner()
    : super(
        name: 'recording',
        pass: (_) async => const PassDone(),
        backoff: BackoffSchedule(),
      );
  final requests = <(String, bool)>[];
  int quiesced = 0;
  @override
  void request(String reason, {bool bypassBackoff = false}) =>
      requests.add((reason, bypassBackoff));
  @override
  Future<void> quiesce() async => quiesced++;
}

class _InsertTriggers extends HistorySyncTriggers {
  _InsertTriggers() : super(request: (_) {});
  int inserts = 0;
  @override
  void localInsert() => inserts++;
}

HistoryEventPayload _event(String uuid) => HistoryEventPayload(
  eventUuid: uuid,
  kind: 'clicked',
  entityType: 'track',
  entityRef: 't-1',
  occurredAt: 1000,
);

/// An API client that fails every request: the scope's default for a case
/// that must not reach the network; a case that needs answers passes its own.
ApiClient _noClient() => testApiClient(
  '',
  MockClient((_) async => throw StateError('no client installed')),
);

/// Runs [body] with the history triggers' two timers (the 1 s debounce after
/// a local insert, the 30 s foreground poll) held in [timers] instead of
/// started; every other timer is the parent zone's.
Future<T> _withHeldTriggerTimers<T>(
  ManualTimers timers,
  Future<T> Function() body,
) => runZoned(
  body,
  zoneSpecification: ZoneSpecification(
    createTimer: (self, parent, zone, duration, callback) =>
        duration == const Duration(seconds: 1) ||
            duration == const Duration(seconds: 30)
        ? timers.call(duration, callback)
        : parent.createTimer(zone, duration, callback),
  ),
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  /// A scope over the test's own overrides only. A case that touches the
  /// database passes one ([seedTestBinding] first when it reads the binding)
  /// and, when the real pass uses the binding, [verifiedGate].
  ProviderContainer scope({
    AppDatabase? db,
    ApiClient? api,
    ServerBindingGate? gate,
    bool verifiedGate = false,
    SingleFlightRunner? runner,
    TestOffline? offline,
    AppInfo? info,
  }) => testContainer(
    db: db,
    api: api ?? (db == null ? null : _noClient()),
    gate: gate,
    overrides: [
      if (verifiedGate) autoVerifiedGateOverride(),
      if (runner != null) historyRunnerProvider.overrideWithValue(runner),
      if (offline != null) offlineModeProvider.overrideWith(() => offline),
      appInfoProvider.overrideWith(
        (ref) async =>
            info ??
            const AppInfo(
              features: FeatureBlocks(history: HistoryFeature(version: 1)),
            ),
      ),
    ],
  );

  test(
    'the recovery member requests a pass; edges bypass the backoff',
    () async {
      final runner = _RecordingRunner();
      final c = scope(
        runner: runner,
        gate: FixedGate(
          const BindingVerified(token: 'token', instanceId: testInstanceId),
          allowsToken: true,
        ),
      );
      final member = c
          .read(recoverablesProvider)
          .singleWhere((m) => m.recoveryPriority == RecoveryPriority.history);
      expect(member.requiresBinding, isTrue);
      expect(member.triggers, RecoveryTrigger.values.toSet());
      expect(
        RecoveryPriority.history,
        lessThan(RecoveryPriority.appInfo),
        reason: 'runs after capabilities are refreshed',
      );
      await member.recover(RecoveryTrigger.coldStart);
      await member.recover(RecoveryTrigger.networkRecovered);
      await member.recover(RecoveryTrigger.appResume);
      expect(runner.requests, [
        ('coldStart', false),
        ('networkRecovered', true),
        ('appResume', true),
      ]);
    },
  );

  test('reset quiesces history after playback and listen recording', () async {
    final runner = _RecordingRunner();
    final c = scope(runner: runner);
    final participants = c.read(localQuiescablesProvider);
    // Only this participant's place; the full list is pinned once, in
    // local_reset_service_test.dart.
    expect(
      participants.map((p) => p.quiesceName),
      containsAllInOrder(['playback', 'listens', 'history']),
    );
    final history = participants.singleWhere((p) => p.quiesceName == 'history');
    await history.quiesce();
    expect(runner.quiesced, 0, reason: 'nothing built: nothing to stop');
    c.read(historyRunnerProvider); // the app builds it at startup
    await participants.singleWhere((p) => p.quiesceName == 'history').quiesce();
    expect(runner.quiesced, 1);
  });

  test('the loss line counts every unsent history event', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db);
    final c = scope(db: db, runner: _RecordingRunner());
    final repo = c.read(historyRepositoryProvider);
    final reset = c.read(localResetServiceProvider);
    expect(await reset.pendingLossSummaries(), isEmpty);
    await repo.insertLocal(token, _event('a'));
    expect(await reset.pendingLossSummaries(), ['1 unsent history event']);
    await repo.insertLocal(token, _event('b'));
    await repo.recordFailure(token, 'b', reason: 'conflict');
    expect(
      await reset.pendingLossSummaries(),
      ['2 unsent history events'],
      reason: 'quarantined events are unsent too',
    );
    // Listens not yet saved as events are unsent too.
    await repo.checkpointDraft(
      token,
      const ListenDraft(
        listenUuid: '66666666-6666-4666-8666-666666666666',
        queueSessionId: 1,
        queueItemId: 1,
        trackUuid: 't-1',
        startedAt: 1000,
        durationSeconds: null,
        accumulatedMicros: 3000000,
        lastCheckpointAt: 4000,
      ),
    );
    expect(await reset.pendingLossSummaries(), ['3 unsent history events']);
  });

  test('offline mode suspends and resumes the foreground poll', () async {
    final offline = TestOffline(false);
    final timers = ManualTimers();
    await _withHeldTriggerTimers(timers, () async {
      final c = scope(runner: _RecordingRunner(), offline: offline);
      c.read(offlineModeProvider);
      final triggers = c.read(historySyncTriggersProvider);
      triggers.setForeground(true);
      expect(triggers.isPolling, isTrue);
      offline.set(true);
      expect(triggers.isPolling, isFalse);
      offline.set(false);
      expect(triggers.isPolling, isTrue);
    });
  });

  test(
    'end to end: a requested pass uploads a local event and clears it',
    () async {
      final db = testDatabase();
      final token = await seedTestBinding(db);
      final posted = <List<String>>[];
      final stored = <Map<String, Object?>>[];
      final api = testApiClient(
        'http://test',
        MockClient((req) async {
          if (req.method == 'POST' && req.url.path == '/history') {
            final events =
                ((jsonDecode(req.body) as Map<String, Object?>)['events']
                        as List)
                    .map((e) => (e as Map)['event_uuid'] as String)
                    .toList();
            posted.add(events);
            for (final uuid in events) {
              stored.add({
                ..._event(uuid).toJson(),
                'revision': stored.length + 1,
                'received_at': 9,
              });
            }
            return http.Response(
              jsonEncode({'acknowledged': events}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (req.url.path == '/history/changes') {
            return http.Response(
              jsonEncode({
                'events': stored,
                'nextCursor': null,
                'latestRevision': stored.length,
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response('not found', 404);
        }),
      );
      // The insert arms the 1 s debounce; it is held, so the one requested
      // pass below is the only one that can run.
      final timers = ManualTimers();
      await _withHeldTriggerTimers(timers, () async {
        final c = scope(db: db, api: api, verifiedGate: true);
        // App info is NOT pre-loaded (as on a cold start); the pass must load
        // it rather than read "unsupported" from a loading value.
        await c.read(serverBindingGateProvider).awaitVerified();
        final repo = c.read(historyRepositoryProvider);
        await repo.insertLocal(token, _event('a'));
        final runner = c.read(historyRunnerProvider);
        runner.request('test', bypassBackoff: true);
        await runner.whenIdle();
      });
      expect(posted, [
        ['a'],
      ]);
      final row = await db
          .customSelect('SELECT pending_upload FROM history_events')
          .getSingle();
      expect(row.read<int>('pending_upload'), 0);
    },
  );

  test('a pass with nothing known about the server fails to retry; a server '
      'answering without the block is a missing capability', () async {
    final db = testDatabase();
    await seedTestBinding(db);
    final unknown = scope(
      db: db,
      verifiedGate: true,
      info: const AppInfo().asBuiltInDefault(),
    );
    await unknown.read(serverBindingGateProvider).awaitVerified();
    final unknownPass = await unknown.read(historySyncServiceProvider).runPass({
      'test',
    });
    expect(unknownPass, isA<PassFailed>());
    expect(
      (unknownPass as PassFailed).reason,
      BackoffReason.transient,
      reason: 'unknown (null), not "not offered"',
    );

    final answered = scope(db: db, verifiedGate: true, info: const AppInfo());
    await answered.read(serverBindingGateProvider).awaitVerified();
    final answeredPass = await answered
        .read(historySyncServiceProvider)
        .runPass({'test'});
    expect(answeredPass, isA<PassFailed>());
    expect(
      (answeredPass as PassFailed).reason,
      BackoffReason.capabilityMissing,
      reason: 'false: the server answered without the block',
    );
  });

  test(
    'a committed local insert notifies the debounce; failed inserts do not',
    () async {
      final db = testDatabase();
      final token = await seedTestBinding(db);
      final triggers = _InsertTriggers();
      final c = testContainer(
        db: db,
        overrides: [historySyncTriggersProvider.overrideWithValue(triggers)],
      );
      final repo = c.read(historyRepositoryProvider);
      await repo.insertLocal(token, _event('debounced'));
      expect(triggers.inserts, 1);
      expect(await repo.localPayload('debounced'), _event('debounced'));
      await expectLater(
        repo.insertLocal(token, _event('debounced')),
        throwsA(anything),
      );
      await expectLater(
        repo.insertLocal('stale-binding', _event('fenced')),
        throwsA(anything),
      );
      expect(
        triggers.inserts,
        1,
        reason: 'notify only durable successful inserts',
      );
    },
  );
}
