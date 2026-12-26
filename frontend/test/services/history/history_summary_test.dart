// The state of the history sync in one line.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/services/history/history_diagnostics.dart';

const _payload = HistoryEventPayload(
  eventUuid: 'mine',
  kind: 'play',
  entityType: 'track',
  entityRef: 'track-abc',
  occurredAt: 1000,
  secondsPlayed: 30,
);

const HistoryConflictPair _conflict = (
  local: _payload,
  server: HistoryServerEvent(payload: _payload, revision: 5, receivedAt: 7),
);

void main() {
  _summaryTests();
}

void _summaryTests() {
  // Each has all that the later ones have, so that it alone decides.
  for (final (summary, state) in <(String, HistoryDiagnostics)>[
    (
      'Server history looks restored',
      const HistoryDiagnostics(
        serverRegressed: true,
        conflicts: [_conflict],
        waitingForServerSupport: true,
        quarantined: 2,
        pending: 3,
        lastError: 'boom',
        frozenListens: 4,
        listenError: 'disk full',
      ),
    ),
    (
      '2 conflicts need your choice',
      const HistoryDiagnostics(
        conflicts: [_conflict, _conflict],
        waitingForServerSupport: true,
        quarantined: 2,
        pending: 3,
        lastError: 'boom',
        frozenListens: 4,
        listenError: 'disk full',
      ),
    ),
    (
      'Waiting for server history support',
      const HistoryDiagnostics(
        waitingForServerSupport: true,
        quarantined: 2,
        pending: 3,
        lastError: 'boom',
        frozenListens: 4,
        listenError: 'disk full',
      ),
    ),
    (
      '2 events held back',
      const HistoryDiagnostics(
        quarantined: 2,
        pending: 3,
        lastError: 'boom',
        frozenListens: 4,
        listenError: 'disk full',
      ),
    ),
    (
      '3 events waiting to upload',
      const HistoryDiagnostics(
        pending: 3,
        lastError: 'boom',
        frozenListens: 4,
        listenError: 'disk full',
      ),
    ),
    (
      'Last sync failed',
      const HistoryDiagnostics(
        lastError: 'boom',
        frozenListens: 4,
        listenError: 'disk full',
      ),
    ),
    (
      '4 listens waiting to be saved',
      const HistoryDiagnostics(frozenListens: 4, listenError: 'disk full'),
    ),
    (
      'A listen could not be saved',
      const HistoryDiagnostics(listenError: 'disk full'),
    ),
    ('Up to date', const HistoryDiagnostics()),
  ]) {
    test('the line is "$summary" before all that is less serious', () {
      expect(state.summary, summary);
    });
  }
}
