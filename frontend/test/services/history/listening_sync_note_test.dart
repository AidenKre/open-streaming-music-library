// Unknown is not zero: the rule behind the statistics page's sync note. The
// pending count is the snapshot's own count of counted listens, never the
// diagnostics' count of every unsent event, which includes clicks.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/history/history_diagnostics.dart';
import 'package:frontend/services/history/listening_sync_note.dart';

void main() {
  ListeningSyncNote note(HistoryDiagnostics? d, {int pending = 0}) =>
      ListeningSyncNote.of(diagnostics: d, pendingListens: pending);

  test('unknown diagnostics: no claim, but the snapshot count is known', () {
    final a = note(null);
    expect(a.syncFailed, isFalse);
    expect(a.pendingListens, 0);
    expect(note(null, pending: 2).pendingListens, 2);
  });

  test('unsent clicks do not count as listens', () {
    final n = note(const HistoryDiagnostics(pending: 5));
    expect(n.pendingListens, 0);
  });

  test(
    'a final refusal keeps the server\'s sentence only while it is a problem',
    () {
      const sentence = 'The server says so.';
      final n = note(
        const HistoryDiagnostics(lastError: 'x', syncRefusal: sentence),
      );
      expect(n.syncFailed, isTrue);
      expect(n.refusal, sentence);
      expect(note(const HistoryDiagnostics(quarantined: 1)).syncFailed, isTrue);
      expect(note(const HistoryDiagnostics(lastError: 'x')).refusal, isNull);
      final unsupported = note(
        const HistoryDiagnostics(
          waitingForServerSupport: true,
          lastError: 'x',
          syncRefusal: sentence,
        ),
      );
      expect(unsupported.syncFailed, isFalse);
      expect(unsupported.refusal, isNull);
      expect(note(null).refusal, isNull);
    },
  );

  test('a listen that cannot be saved is no failed sync', () {
    for (final d in const [
      HistoryDiagnostics(frozenListens: 1, syncRefusal: 'Refused.'),
      HistoryDiagnostics(listenError: 'x', syncRefusal: 'Refused.'),
    ]) {
      expect(note(d).syncFailed, isFalse);
      expect(note(d).refusal, isNull);
    }
  });
}
