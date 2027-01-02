import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/repositories/sync_cursor_store.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/history/history_sync_service.dart';

import '../../helpers/fake_history_api.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';

/// What a pass that met an error ended in and showed. No reason: parked.
/// `reported` holds the connection of each report of another server.
typedef _End = ({
  BackoffReason? reason,
  Duration? retryAfter,
  String? lastError,
  String? syncRefusal,
  bool waitingForServerSupport,
  List<int?> reported,
});

_End _end(
  BackoffReason? reason, {
  Duration? retryAfter,
  String? lastError,
  String? syncRefusal,
  bool waitingForServerSupport = false,
  List<int?> reported = const [],
}) => (
  reason: reason,
  retryAfter: retryAfter,
  lastError: lastError,
  syncRefusal: syncRefusal,
  waitingForServerSupport: waitingForServerSupport,
  reported: reported,
);

final _errors = <String, (Exception, _End)>{
  'another server': (
    ServerInstanceChangedException(
      boundInstanceId: 'inst-1',
      servedBy: 'inst-2',
    ),
    _end(BackoffReason.offline, reported: [7]),
  ),
  'no sign-in sent': (
    const TokenWithheldException(),
    _end(BackoffReason.offline),
  ),
  'an answer that breaks the rules': (
    HistoryProtocolException('Out of order'),
    _end(BackoffReason.transient, lastError: 'Out of order'),
  ),
  'no network': (
    NetworkException('no route', attemptsMade: 3),
    _end(
      BackoffReason.transient,
      lastError: 'NetworkException(3 attempts): no route',
    ),
  ),
  '401': (ApiException(401, '{"detail":"Sign in again."}'), _end(null)),
  '404': (
    ApiException(404, '{"detail":"Not Found"}'),
    _end(
      BackoffReason.capabilityMissing,
      lastError: 'Not Found',
      waitingForServerSupport: true,
    ),
  ),
  '500': (
    ApiException(
      500,
      '{"detail":{"message":"The history is damaged.","retryable":false}}',
    ),
    _end(
      BackoffReason.transient,
      lastError: 'The history is damaged.',
      syncRefusal: 'The history is damaged.',
    ),
  ),
  '503 with a wait': (
    ApiException(
      503,
      '{"detail":"Busy"}',
      headerRetryAfter: const Duration(seconds: 30),
    ),
    _end(
      BackoffReason.transient,
      retryAfter: const Duration(seconds: 30),
      lastError: 'Busy',
    ),
  ),
};

/// Runs one pass that meets [error] while it sends, or else while it reads.
Future<_End> _passThatMeets(Exception error, {required bool sending}) async {
  final db = testDatabase();
  final token = await seedTestBinding(db);
  final repository = HistoryRepository(db);
  final reported = <int?>[];
  final service = HistorySyncService(
    repository: repository,
    api: FakeHistoryApi(
      onPost: (_) async => throw error,
      onChanges: (_, _) async => sending
          ? const HistoryPage(events: [], nextCursor: null, latestRevision: 0)
          : throw error,
    ),
    cursors: SyncCursorStore(db),
    verifiedToken: () => token,
    isOffline: () => false,
    supportsHistory: () async => true,
    verifiedConnection: () => 7,
    onServerInstanceChanged: (_, connection) => reported.add(connection),
  );
  if (sending) {
    await repository.insertLocal(
      token,
      const HistoryEventPayload(
        eventUuid: 'e-1',
        kind: 'play',
        entityType: 'track',
        entityRef: 't-1',
        occurredAt: 1000,
        secondsPlayed: 30.5,
      ),
    );
  }

  final outcome = await service.runPass({'timer'});

  if (sending) {
    final next = await repository.nextUploadBatch(token);
    expect(next?.toJson(), {
      'events': [
        {
          'event_uuid': 'e-1',
          'kind': 'play',
          'entity_type': 'track',
          'entity_ref': 't-1',
          'occurred_at': 1000,
          'seconds_played': 30.5,
          'track_length': null,
        },
      ],
    }, reason: 'the event still waits to be sent');
  }
  final failed = outcome is PassFailed ? outcome : null;
  if (failed == null) expect(outcome, isA<PassParked>());
  final status = service.status.value;
  return (
    reason: failed?.reason,
    retryAfter: failed?.retryAfter,
    lastError: status.lastError,
    syncRefusal: status.syncRefusal,
    waitingForServerSupport: status.waitingForServerSupport,
    reported: reported,
  );
}

void _expectEnd(_End actual, _End expected, String direction) {
  expect(actual.reported, expected.reported, reason: direction);
  // Records compare a list by identity: it was compared above.
  expect(
    (
      actual.reason,
      actual.retryAfter,
      actual.lastError,
      actual.syncRefusal,
      actual.waitingForServerSupport,
    ),
    (
      expected.reason,
      expected.retryAfter,
      expected.lastError,
      expected.syncRefusal,
      expected.waitingForServerSupport,
    ),
    reason: direction,
  );
}

void main() {
  for (final MapEntry(key: name, value: (error, expected)) in _errors.entries) {
    test('$name means the same while sending and while reading', () async {
      _expectEnd(
        await _passThatMeets(error, sending: true),
        expected,
        'sending',
      );
      _expectEnd(
        await _passThatMeets(error, sending: false),
        expected,
        'reading',
      );
    });
  }
}
