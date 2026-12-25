// The one note about what the numbers may lack.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/history/history_diagnostics.dart';

import 'stats_harness.dart';

const _failed = HistoryDiagnostics(pending: 2, lastError: 'timeout');

void main() {
  _causeTests();
  _knownTests();
}

void _causeTests() {
  for (final (name, pending, diagnostics, note) in <_Case>[
    (
      'a failed history sync',
      0,
      const HistoryDiagnostics(lastError: 'timeout'),
      "Couldn't sync your listening history.",
    ),
    (
      "a refused one, with the server's sentence",
      0,
      const HistoryDiagnostics(lastError: '409', syncRefusal: 'Disk is full.'),
      "Couldn't sync your listening history. Disk is full.",
    ),
    (
      'listens that wait',
      2,
      const HistoryDiagnostics(pending: 5),
      '2 listens from this device are not uploaded yet.',
    ),
    (
      'one listen that waits',
      1,
      const HistoryDiagnostics(pending: 1),
      '1 listen from this device is not uploaded yet.',
    ),
    (
      'both, the sync first',
      2,
      _failed,
      "Couldn't sync your listening history.",
    ),
    (
      'a server that does not sync the history, only the listens that wait',
      2,
      const HistoryDiagnostics(
        pending: 2,
        lastError: '404',
        waitingForServerSupport: true,
      ),
      '2 listens from this device are not uploaded yet.',
    ),
    (
      'a listen that could not be saved, and claims no failed sync',
      1,
      const HistoryDiagnostics(pending: 1, frozenListens: 1),
      '1 listen could not be saved on this device yet.',
    ),
    (
      'a listen that was saved only later, no more',
      0,
      const HistoryDiagnostics(listenError: 'locked'),
      null,
    ),
    ('neither', 0, const HistoryDiagnostics(), null),
  ]) {
    test('the note tells of $name', () async {
      final h = await StatsHarness.create([
        for (var day = 1; day <= pending; day++)
          listen(winter(2026, 12, day), isPending: true),
        listen(winter(2026, 12, 3)),
      ]);
      h.press();
      h.diagnostics = diagnostics;
      final state = await h.shows(
        (state) => state.numbers != null && state.note == note,
      );
      expect(state.listeningTime, '0 h ${10 * (pending + 1)} m');
    });
  }
}

void _knownTests() {
  test('the note goes once the listens are uploaded, and says no number that '
      'is not known', () async {
    final h = await StatsHarness.create([
      listen(winter(2026, 12, 1), isPending: true),
      listen(winter(2026, 11, 30), isPending: true),
    ]);
    // Nothing is known of the history sync yet.
    expect(
      (await h.open()).note,
      '1 listen from this device is not uploaded yet.',
    );
    h.commands.pressPrevious();
    expect(h.state.numbers, isNull);
    expect(h.state.note, isNull);
    expect((await h.showsNumbers()).note, isNotNull);

    h.diagnostics = const HistoryDiagnostics();
    await h.shows((state) => state.note == null);
  });
}

typedef _Case = (String, int, HistoryDiagnostics, String?);
