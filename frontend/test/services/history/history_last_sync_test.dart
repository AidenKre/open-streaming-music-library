import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app_info.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/fake_history_api.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

final _firstEnd = DateTime.utc(2026, 3, 4, 5, 6, 7);
final _secondEnd = DateTime.utc(2026, 3, 4, 6, 6, 7);

late FakeClock _clock;
late AppDatabase _db;
late String _token;
late FakeHistoryApi _api;
late ProviderContainer _scope;

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    _clock = FakeClock(startUtcMs: _firstEnd.millisecondsSinceEpoch);
    _db = testDatabase();
    _token = await seedTestBinding(_db);
    _api = FakeHistoryApi();
    _answerWell();
    _scope = testContainer(
      db: _db,
      clock: _clock,
      offline: false,
      overrides: [
        autoVerifiedGateOverride(),
        historyApiProvider.overrideWithValue(_api),
        appInfoProvider.overrideWith(
          (ref) async => const AppInfo(
            features: FeatureBlocks(history: HistoryFeature(version: 1)),
          ),
        ),
      ],
    );
    await _scope.read(serverBindingGateProvider).awaitVerified();
  });

  _goodEndTests();
  _otherEndTests();
}

void _answerWell() => _api
  ..onPost = ((batch) async => batch.eventUuids)
  ..onChanges = (_, _) async =>
      const HistoryPage(events: [], nextCursor: null, latestRevision: 100);

HistoryEventPayload _event(String uuid, {String kind = HistoryKind.play}) =>
    HistoryEventPayload(
      eventUuid: uuid,
      kind: kind,
      entityType: 'track',
      entityRef: 't-1',
      occurredAt: 1000,
    );

Future<void> _record(HistoryEventPayload event) =>
    HistoryRepository(_db).insertLocal(_token, event);

Future<PassOutcome> _pass() =>
    _scope.read(historySyncServiceProvider).runPass({'test'});

Future<LastSyncs> _known() => _scope.read(lastSyncsProvider.future);

LastSyncs _synced(DateTime time, {required int listens}) =>
    LastSyncs(endedAt: {SyncJob.history: time}, listensSent: listens);

ApiException _http(int status, String detail) =>
    ApiException(status, '{"detail": $detail}');

void _goodEndTests() {
  test('a history pass that ends well has its time kept with the listens sent '
      'since the time before, and a play request is no listen', () async {
    await _record(_event('a'));
    await _record(_event('b', kind: HistoryKind.clicked));
    await _record(_event('c'));
    expect(await _pass(), isA<PassDone>());
    expect(await _known(), _synced(_firstEnd, listens: 2));

    _clock.advance(const Duration(hours: 1));
    expect(await _pass(), isA<PassDone>());
    expect(await _known(), _synced(_secondEnd, listens: 0));
  });
}

/// How a pass that sends the listens `a` and `b` can end other than well, and
/// the count of the next good end, which sends one listen more.
final _otherEnds = <String, ({void Function() answer, int nextCount})>{
  'leaves work for the next one': (
    answer: () => _api.onChanges = (after, _) async => HistoryPage(
      events: [
        HistoryServerEvent(
          payload: _event('server-$after'),
          revision: after + 1,
          receivedAt: 9,
        ),
      ],
      nextCursor: after + 1,
      latestRevision: 100,
    ),
    nextCount: 3,
  ),
  'is blocked by another payload of a listen': (
    answer: () => _api.onChanges = (_, _) async => HistoryPage(
      events: [
        HistoryServerEvent(
          payload: _event('a', kind: HistoryKind.clicked),
          revision: 1,
          receivedAt: 9,
        ),
      ],
      nextCursor: null,
      latestRevision: 1,
    ),
    nextCount: 3,
  ),
  'finds no history on the server': (
    answer: () => _api.onChanges = (_, _) async => throw _http(404, '"gone"'),
    nextCount: 3,
  ),
  'is answered as signed out': (
    answer: () => _api.onChanges = (_, _) async => throw _http(401, '"out"'),
    nextCount: 3,
  ),
  'throws': (
    answer: () =>
        _api.onChanges = (_, _) async => throw StateError('disk I/O error'),
    nextCount: 3,
  ),
  'has one of its two listens acknowledged': (
    answer: () => _api.onPost = (_) async => ['a'],
    nextCount: 3,
  ),
  'has a listen refused': (
    answer: () => _api.onPost = (batch) async => batch.eventUuids.contains('b')
        ? throw _http(409, '{"conflicting_event_uuids": ["b"]}')
        : batch.eventUuids,
    nextCount: 2,
  ),
};

void _otherEndTests() {
  for (final MapEntry(key: how, value: (:answer, :nextCount))
      in _otherEnds.entries) {
    test('a history pass that $how leaves the earlier time, and the listens '
        'it sent count for the next', () async {
      await _record(_event('first'));
      await _pass();
      _clock.advance(const Duration(hours: 1));
      await _record(_event('a'));
      await _record(_event('b'));

      answer();
      await _pass();
      expect(await _known(), _synced(_firstEnd, listens: 1));

      _answerWell();
      await _record(_event('last'));
      expect(await _pass(), isA<PassDone>());
      expect(await _known(), _synced(_secondEnd, listens: nextCount));
    });
  }

  test('a history pass a reset fenced leaves the earlier time', () async {
    await _pass();
    _clock.advance(const Duration(hours: 1));
    await _record(_event('a'));
    _api.onPost = (batch) async {
      await ServerBindingRepository(_db).fence();
      return batch.eventUuids;
    };

    expect(await _pass(), isA<PassDone>());

    expect(await _known(), _synced(_firstEnd, listens: 0));
  });
}
