// What reads the page again, and what a library sync changes on it.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/sync_line.dart';

import '../../helpers/run_async_until.dart';
import 'duplicates_harness.dart';

void main() {
  _refreshTests();
  _heldSyncTests();
  _returnTests();
  _lostConnectionTests();
  _syncTests();
  _signOutTests();
}

void _refreshTests() {
  test('Refresh syncs the library and then reads the summary, the unfinished '
      'deletions and the list from its first page', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('x');
    expect(h.sync.userSyncs, isEmpty);
    expect(h.deletions.unfinishedReads, 1);
    unawaited(h.commands.pressRefresh());
    unawaited(h.commands.pressRefresh());
    expect(h.sync.userSyncs, hasLength(1));
    expect((h.lists.length, h.summaries), (2, 1));

    h.server.pairs = [
      dupPair('b1', 'b2'),
      ...h.server.pairs,
      dupPair('n1', 'n2', band: 'possible', status: 'dismissed'),
    ];
    h.states.clear();
    h.runSync();
    h.sync.userSyncs.single.complete(const NoSyncLine());
    await h.showsSummed('x 4 of 6, 1 dismissed');
    expect(h.lists.skip(2), [
      'listDuplicates open null',
      'listDuplicates open m1|m2',
    ]);
    expect(h.summaries, 2);
    expect(h.deletions.unfinishedReads, 2);
    // Nothing on screen gave way to a spinner.
    expect({for (final state in h.states) state.letter}, {'x'});
    expect(
      {for (final state in h.states) state.summaryStatus},
      {const ReadyStatus()},
    );
    unawaited(h.commands.pressRefresh());
    expect(h.sync.userSyncs, hasLength(2));
  });

  for (final (name, line) in const [
    ('failed', SyncFailedLine()),
    ('refused', SyncRefusedLine('The library is locked.')),
  ]) {
    test('a $name sync leaves the pair and the counts, with its line '
        'above', () async {
      final h = await DuplicatesHarness.opened();
      await h.goTo('f');
      h.server.pairs = [];
      unawaited(h.commands.pressRefresh());
      h.runSync(line: line);
      h.sync.userSyncs.single.complete(line);
      await h.shows((state) => state.syncLine == line);
      await pumpEventQueue();
      expect(h.state.summed, 'f 2 of 5, 0 dismissed');
      expect(h.state.status, const ReadyStatus());
      expect((h.lists.length, h.summaries), (1, 1));
      expect(h.deletions.unfinishedReads, 1);
    });
  }

  test('offline Refresh is off', () async {
    final h = await DuplicatesHarness.opened();
    h.goOffline();
    expect(h.state.canRefresh, isFalse);
    expect(h.state.summed, 'm 1 of 5, 0 dismissed');
    unawaited(h.commands.pressRefresh());
    expect(h.sync.userSyncs, isEmpty);
  });

  test('a list that could not be read again stays, and Try again reads it from '
      'the first page', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('f');
    h.server.errors.addAll({
      DuplicatesCall.list: apiError(500, 'boom'),
      DuplicatesCall.summary: apiError(500, 'boom'),
    });
    unawaited(h.commands.pressRefresh());
    h.sync.userSyncs.single.complete(const NoSyncLine());
    await h.shows((state) => state.moreStatus is ErrorStatus);
    expect(h.state.moreError, "Couldn't load possible duplicates.");
    expect(h.state.summed, 'f 2 of 5, 0 dismissed');
    expect(h.state.summaryStatus, const ReadyStatus());
    h.server.errors.clear();
    h.server.forget('f1');
    h.commands.retry();
    await h.showsSummed('x 2 of 4, 0 dismissed');
  });
}

void _returnTests() {
  test('returning to the page reads it again without a sync, and keeps the '
      'pair while it is still listed', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('x');
    h.server.forget('m1');
    h
      ..coverWith(const OpenStats())
      ..goBack();
    await h.showsSummed('x 2 of 4, 0 dismissed');
    expect(h.deletions.unfinishedReads, 2);

    h.coverWith(const OpenStats());
    h.server.forget('x1');
    h.goBack();
    await h.showsSummed('c 2 of 3, 0 dismissed');
    expect(h.sync.userSyncs, isEmpty);
    expect((h.sync.syncs, h.sync.freshSyncs), (0, 0));
  });

  test('the first pair stays on screen when another one comes before '
      'it', () async {
    final h = await DuplicatesHarness.opened();
    // A whole page of them.
    h.server.pairs = [
      dupPair('b1', 'b2'),
      dupPair('d1', 'd2'),
      ...h.server.pairs,
    ];
    h
      ..coverWith(const OpenStats())
      ..states.clear()
      ..goBack();
    await h.showsSummed('m 3 of 7, 0 dismissed');
    expect({for (final state in h.states) state.letter}, {'m'});
  });

  test('a late answer after the page was closed changes nothing', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('x');
    h.server.held.add(DuplicatesCall.list);
    h
      ..coverWith(const OpenStats())
      ..goBack()
      ..goBack();
    await h.container.pump();
    h.states.clear();
    await h.release(DuplicatesCall.list);
    expect(h.states, isEmpty);

    h.server.held.clear();
    await h.open();
    await h.showsSummed('m 1 of 5, 0 dismissed');
  });
}

void _lostConnectionTests() {
  for (final call in [DuplicatesCall.list, DuplicatesCall.summary]) {
    test('a ${call.name} that the connection is lost for behind another page '
        'is asked for again only on the return', () async {
      final h = DuplicatesHarness();
      h.server
        ..held.add(call)
        ..errors[call] = const LibraryToolsNotConnected();
      await h.open();
      h.coverWith(const OpenStats());
      // The connection counts as verified still, as it does in the app.
      h.goOffline();
      h.server.held.clear();
      await h.release(call);
      await pumpEventQueue();
      expect((h.lists.length, h.summaries), (1, 1));
      expect(h.deletions.unfinishedReads, 1);

      h.goBack();
      await h.shows((state) => state.isOffline);
      h.server.errors.clear();
      h.goOnline();
      await h.showsSummed('m 1 of 5, 0 dismissed');

      // A sign-out while it waits for the server ends the wait too.
      final asked = h.server.calls.length;
      h.server.bindingVerified = false;
      h.commands.setFilter(DuplicatePairStatus.dismissed);
      await pumpEventQueue();
      h.container.dispose();
      h.server.bindingVerified = true;
      await pumpEventQueue();
      expect(h.server.calls, hasLength(asked));
    });
  }
}

void _syncTests() {
  test('a finished sync removes the pairs of the tracks it deleted, and reads '
      'the summary again without a spinner', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('f');
    h.server
      ..forget('f2')
      ..held.add(DuplicatesCall.summary);
    h.states.clear();
    h.runSync(deleted: {'f2', 'q7'});
    await h.release(DuplicatesCall.summary);
    await h.showsSummed('x 2 of 4, 0 dismissed');
    expect(h.summaries, 2);
    expect(
      {for (final state in h.states) state.summaryStatus},
      {const ReadyStatus()},
    );
    // Only the page after it was read.
    expect(h.lists.skip(1), ['listDuplicates open f1|f2']);

    await h.goTo('a');
    h.server.forget('a1');
    h.runSync(deleted: {'a1'});
    expect(h.state.letter, 'c');
    await h.release(DuplicatesCall.summary);
    expect(h.state.summed, 'c 3 of 3, 0 dismissed');
  });

  test('a page that was asked for before the sync does not bring them '
      'back', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('f');
    h.server.held.add(DuplicatesCall.list);
    h.commands.pressNext();
    h.server.forget('x1');
    h.runSync(deleted: {'x1'});
    await h.release(DuplicatesCall.list);
    await h.showsSummed('c 3 of 4, 0 dismissed');
  });

  test('only the newest summary counts', () async {
    final h = await DuplicatesHarness.opened();
    h.server
      ..held.add(DuplicatesCall.summary)
      ..forget('a1');
    h.runSync();
    h.server.forget('c1');
    h.runSync();
    await h.release(DuplicatesCall.summary);
    expect(h.state.summed, 'm 1 of 5, 0 dismissed');
    await h.release(DuplicatesCall.summary);
    expect(h.state.summed, 'm 1 of 3, 0 dismissed');
  });

  test('pairs that the server found since are shown once those that were read '
      'are decided', () async {
    final all = fivePairs();
    final h = await DuplicatesHarness.opened(
      server: FakeDuplicatesServer([all.first]),
    );
    h.server.pairs = all;
    h.setAside();
    await h.showsSummed('f 1 of 4, 1 dismissed');
  });

  test('pairs that were decided elsewhere leave the list with the next '
      'summary', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('a');
    h.server
      ..forget('m1')
      ..forget('f1');
    h.runSync();
    await h.showsSummed('a 3 of 3, 0 dismissed');
  });

  test('a list read again asks for large pages when the pair on screen may be '
      'far down', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('a');
    expect(h.server.limits, everyElement(isNull));
    h.server.limits.clear();
    unawaited(h.commands.pressRefresh());
    h.runSync();
    h.sync.userSyncs.single.complete(const NoSyncLine());
    await turnsUntil(
      () => h.server.limits.length == 3,
      reason: 'all three pages are read again',
    );
    expect(h.server.limits, everyElement(100));
  });

  test('an end of a sync with nothing deleted reads only the summary, and one '
      'that failed reads nothing', () async {
    final h = await DuplicatesHarness.opened();
    h.runSync(line: const SyncFailedLine());
    expect(h.summaries, 1);
    h.runSync();
    expect(h.summaries, 2);
    expect(h.lists, hasLength(1));
  });
}

void _signOutTests() {
  test('nothing of the last sign-in is shown after a new one', () async {
    final h = await DuplicatesHarness.opened();
    h.server.held.addAll([DuplicatesCall.list, DuplicatesCall.dismiss]);
    h.setAside();
    await h.goTo('f');
    h.commands.pressNext();
    h.states.clear();
    h.container.dispose();
    await h.server.release(DuplicatesCall.list);
    await h.server.release(DuplicatesCall.dismiss);
    expect(h.states, isEmpty);

    final next = await DuplicatesHarness.opened();
    expect(next.state.summed, 'm 1 of 5, 0 dismissed');
    expect(next.toasts, isEmpty);
  });
}

void _heldSyncTests() {
  for (final (how, end) in <(String, void Function(Completer<SyncLine?>))>[
    ('well', (sync) => sync.complete(const NoSyncLine())),
    ('with a failure', (sync) => sync.complete(const SyncFailedLine())),
    ('with an error', (sync) => sync.completeError(StateError('no server'))),
  ]) {
    test('a refresh is over once its sync has ended $how, and a second press '
        'starts none', () async {
      final h = await DuplicatesHarness.opened();
      final ended = <String>[];
      final presses = [
        for (final press in ['first', 'second'])
          h.commands.pressRefresh().then((_) => ended.add(press)),
      ];
      await h.container.pump();
      expect(h.sync.userSyncs, hasLength(1));
      expect(ended, isEmpty);

      end(h.sync.userSyncs.single);
      await Future.wait(presses);
      expect(ended, ['first', 'second']);

      final next = h.commands.pressRefresh();
      expect(h.sync.userSyncs, hasLength(2));
      h.sync.userSyncs.last.complete(const NoSyncLine());
      await next;
    });
  }
}
