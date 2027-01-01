// Dismiss on a row of the Deletions page.
import 'package:flutter_test/flutter_test.dart';

import 'deletions_harness.dart';

void _dismissTests() => group('Dismiss', () {
  for (final (status, itemStatus, title) in [
    ('failed', 'busy', 'Could not delete 2 tracks'),
    ('partial', 'busy', 'Some of 2 tracks were not deleted'),
  ]) {
    test('a deletion that ended as $status leaves the notifications when it is '
        'dismissed, and its row stays', () async {
      final h = await DeletionsHarness.create();
      final id = await h.delete(['a', 'b']);
      await h.showsPage();
      h.serverEnds(id, status, itemStatus: itemStatus);
      await h.poll();
      final ended = await h.shows((state) => state.receipts.isNotEmpty);
      expect(ended.row(id).offersDismiss, isTrue);
      await h.container.pump();
      expect(h.told, [title]);

      h.commands.pressDismiss(id);
      final state = await h.shows((state) => !state.row(id).offersDismiss);

      expect(state.second, [id]);
      expect(state.first, isEmpty);
      await h.container.pump();
      expect(h.told, isEmpty);
    });
  }

  test('a refused deletion and one without a known end keep their row in the '
      'first part when they are dismissed', () async {
    final h = await DeletionsHarness.create();
    final unknown = await h.delete(['a']);
    h.api.serverJobs.remove(unknown);
    await h.poll();
    h.api.onCreateJob = (_) async =>
        throw apiError(409, 'operation_conflict', retryable: false);
    final refused = await h.delete(['b']);
    await h.showsPage();

    h.commands
      ..pressDismiss(unknown)
      ..pressDismiss(refused);
    final state = await h.shows(
      (state) => state.notInReceipts.every((row) => !row.offersDismiss),
    );

    expect(state.first, [refused, unknown]);
    await h.container.pump();
    expect(h.told, isEmpty);
  });

  test('a deletion that still runs, one that worked and a receipt of another '
      'device offer no Dismiss', () async {
    final h = await DeletionsHarness.create();
    h.serverHas('elsewhere', 'failed', createdAt: 100);
    final done = await h.delete(['a']);
    final running = await h.delete(['b']);
    h.serverEnds(done, 'succeeded', itemStatus: 'deleted');
    await h.poll();

    await h.showsPage();
    h.commands.pressDismiss(running);
    final state = h.state;

    expect(state.first, [running]);
    expect(state.second, [done, 'elsewhere']);
    expect(h.historyReads, [null]);
    expect(
      [
        ...state.notInReceipts,
        ...state.receipts,
      ].map((row) => row.offersDismiss),
      everyElement(isFalse),
    );
    expect(h.deletions.manager.acknowledged.value, isEmpty);
  });

  for (final (isDismissed, told) in [
    (true, <String>[]),
    (false, ['Could not delete 1 track']),
  ]) {
    test('after a restart a failed deletion that was '
        '${isDismissed ? '' : 'not '}dismissed is '
        '${isDismissed ? 'not ' : ''}told again', () async {
      final h = await DeletionsHarness.create();
      final id = await h.delete(['a']);
      await h.showsPage();
      h.serverEnds(id, 'failed', itemStatus: 'busy');
      await h.poll();
      await h.shows((state) => state.receipts.isNotEmpty);

      if (isDismissed) h.commands.pressDismiss(id);

      expect(await h.toldAfterRestart(), told);
    });
  }
});

void main() {
  _dismissTests();
}
