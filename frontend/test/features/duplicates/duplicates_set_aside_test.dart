// The pair on screen and the counts after a pair was decided on.
import 'dart:math' show Random;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_exception.dart';
import 'package:frontend/models/app/destination.dart';

import '../../helpers/run_async_until.dart';
import 'duplicates_harness.dart';

void main() {
  _placeTests();
  _undoTests();
  _restoreTests();
  _sendingTests();
  _lostAnswerTests();
  _anyOrderTests();
}

void _placeTests() {
  test('a pair that is set aside gives way to the one after it, and the last '
      'one to the one before', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('x');
    h.setAside();
    expect(h.state.summed, 'c 3 of 4, 1 dismissed');
    await h.goTo('a');
    h.setAside();
    expect(h.state.summed, 'c 3 of 3, 2 dismissed');
    expect(h.state.canGoNext, isFalse);
  });

  test('when the pair after it is on a page that was not read, that page is '
      'read', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('f');
    h.server.held.add(DuplicatesCall.list);
    h.setAside();
    expect(h.state.summed, '- - of 4, 1 dismissed');
    expect(h.state.status, const LoadingStatus());
    expect((h.state.canGoPrevious, h.state.canGoNext), (false, false));
    await h.release(DuplicatesCall.list);
    expect(h.state.summed, 'x 2 of 4, 1 dismissed');
  });

  test('if that page fails the one before is shown, until Try again', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('f');
    h.server.errors[DuplicatesCall.list] = apiError(500, 'boom');
    h.setAside();
    await h.showsSummed('m 1 of 4, 1 dismissed');
    expect(h.state.moreError, "Couldn't load more pairs.");
    h.server.errors.clear();
    h.commands.retry();
    await h.showsSummed('x 2 of 4, 1 dismissed');
  });

  test('the same press twice, or one for the other list, sets no other pair '
      'aside', () async {
    final h = await DuplicatesHarness.opened();
    h.commands.pressRestore('m1|m2');
    expect(h.state.letter, 'm');
    h.commands
      ..pressSetAside('m1|m2')
      ..pressSetAside('m1|m2');
    expect(h.state.summed, 'f 1 of 4, 1 dismissed');
    h.goOffline();
    expect(h.state.canDecide, isFalse);
    h.setAside();
    expect(h.state.summed, 'f 1 of 4, 1 dismissed');
    h.goOnline();
    await h.decided();
    expect(h.server.idsOn('dismissed'), ['m1|m2']);
  });
}

void _undoTests() {
  test('Undo shows the pair again, also the last and the only one; after '
      'another press the page stays where it is', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('a');
    h.setAside();
    expect(h.state.letter, 'c');
    h.pressUndo();
    expect(h.state.summed, 'a 5 of 5, 0 dismissed');

    await h.goTo('a');
    h.commands
      ..pressPrevious()
      ..pressPrevious();
    h.setAside();
    expect(h.state.summed, 'c 3 of 4, 1 dismissed');
    h.commands.pressNext();
    h.pressUndo();
    expect(h.state.summed, 'a 5 of 5, 0 dismissed');

    final only = await DuplicatesHarness.opened(
      server: FakeDuplicatesServer([fivePairs().first]),
    );
    only.setAside();
    expect(only.state.summed, '- - of 0, 1 dismissed');
    expect(only.state.status, isA<EmptyStatus>());
    only.pressUndo();
    expect(only.state.summed, 'm 1 of 1, 0 dismissed');
  });

  test('Undo brings back a last pair that the list was read without', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('a');
    h.setAside();
    await h.decided();
    h
      ..coverWith(const OpenStats())
      ..goBack();
    await turnsUntil(
      () => h.lists.length == 5,
      reason: 'the list is read again',
    );
    await pumpEventQueue();
    expect(h.state.summed, 'c 4 of 4, 1 dismissed');
    h.pressUndo();
    expect(h.state.summed, 'c 4 of 5, 0 dismissed');
    await h.goTo('a');
    expect(h.state.summed, 'a 5 of 5, 0 dismissed');
  });

  test('Undo works after the page was left, and a refused one is told '
      'there', () async {
    final h = await DuplicatesHarness.opened();
    h.setAside();
    await h.decided();
    h.goBack();
    await h.container.pump();
    h.pressUndo();
    await h.open();
    await h.showsSummed('m 1 of 5, 0 dismissed');

    h.setAside();
    await h.decided();
    h.server.errors[DuplicatesCall.restore] = apiError(409, 'busy');
    h.pressUndo();
    expect(h.state.summed, 'm 1 of 5, 0 dismissed');
    await h.showsSummed('f 1 of 4, 1 dismissed');
    expect(h.toasts.last, "Couldn't undo. The pair stays under Dismissed.");
  });
}

void _restoreTests() {
  test('Restore moves the pair to Open and corrects both counts', () async {
    final h = await DuplicatesHarness.opened(
      server: FakeDuplicatesServer([
        ...fivePairs(status: 'dismissed').take(3),
        ...fivePairs().skip(3),
      ]),
    );
    expect(h.state.summed, 'c 1 of 2, 3 dismissed');
    h.commands.setFilter(DuplicatePairStatus.dismissed);
    await h.shows((state) => state.letter == 'm');
    h.commands.pressNext();
    h.server.held.addAll([DuplicatesCall.restore, DuplicatesCall.list]);
    h.restore();
    expect(h.state.summed, '- - of 2, 3 open');

    // The list of Open is read before the server has carried it out.
    h.commands.setFilter(DuplicatePairStatus.open);
    h.server.held.remove(DuplicatesCall.list);
    await h.release(DuplicatesCall.list);
    await h.release(DuplicatesCall.list);
    expect(h.state.summed, 'f 1 of 3, 2 dismissed');
    await h.release(DuplicatesCall.restore);
    await h.decided();
    expect(h.state.summed, 'f 1 of 3, 2 dismissed');
    expect(h.server.idsOn('open'), ['f1|f2', 'c1|c2', 'a1|a2']);
  });

  test('a restored pair of a page that was not read yet comes with that '
      'page', () async {
    final h = await DuplicatesHarness.opened(
      server: FakeDuplicatesServer([
        ...fivePairs().take(4),
        fivePairs(status: 'dismissed').last,
      ]),
    );
    h.commands.setFilter(DuplicatePairStatus.dismissed);
    await h.shows((state) => state.letter == 'a');
    h.server.held.add(DuplicatesCall.restore);
    h.restore();
    h.commands.setFilter(DuplicatePairStatus.open);
    await h.showsSummed('m 1 of 5, 0 dismissed');
    final shown = [h.state.letter];
    while (h.state.canGoNext) {
      h.commands.pressNext();
      await h.shows((state) => state.moreStatus is ReadyStatus);
      shown.add(h.state.letter);
    }
    expect(shown, ['m', 'f', 'x', 'c', 'a']);
  });
}

void _sendingTests() {
  test('a pair whose decision is being sent does not come back when the list '
      'is read again', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('f');
    final before = h.server.pairs;
    h.server.held.add(DuplicatesCall.dismiss);
    h.commands.pressPrevious();
    h.setAside();
    await turnsUntil(
      () => h.server.waiting(DuplicatesCall.dismiss) == 1,
      reason: 'the decision is sent',
    );
    final after = h.server.pairs;
    // The server has not carried it out when it lists and counts the pairs.
    h.server.pairs = before;
    h
      ..coverWith(const OpenStats())
      ..goBack();
    await turnsUntil(
      () => h.lists.length == 2 && h.summaries == 2,
      reason: 'the page is read again',
    );
    await pumpEventQueue();
    expect(h.state.summed, 'f 1 of 4, 1 dismissed');
    h.server.pairs = after;
    await h.release(DuplicatesCall.dismiss);
    await pumpEventQueue();
    expect(h.state.summed, 'f 1 of 4, 1 dismissed');
    expect(h.summaries, 3);
  });

  test('a summary that may or may not count it is not used', () async {
    final h = await DuplicatesHarness.opened();
    h.server.held.add(DuplicatesCall.dismiss);
    h.setAside();
    await turnsUntil(
      () => h.server.waiting(DuplicatesCall.dismiss) == 1,
      reason: 'the server has carried it out',
    );
    h.runSync();
    await pumpEventQueue();
    expect(h.summaries, 2);
    expect(h.state.summed, 'f 1 of 4, 1 dismissed');
    await h.release(DuplicatesCall.dismiss);
    await h.showsSummed('f 1 of 4, 1 dismissed');
  });

  test('a refused one brings the pair back with its counts', () async {
    final h = await DuplicatesHarness.opened();
    h.server.errors[DuplicatesCall.dismiss] = apiError(409, 'busy');
    h.setAside();
    expect(h.state.summed, 'f 1 of 4, 1 dismissed');
    await h.showsSummed('m 1 of 5, 0 dismissed');
    expect(h.summaries, 1);
  });

  test('a pair the server no longer knows leaves the list and its '
      'count', () async {
    final h = await DuplicatesHarness.opened();
    h.server.forget('m1');
    h.setAside();
    await h.showsSummed('f 1 of 4, 0 dismissed');
    expect(h.toasts.last, 'This pair is no longer in your library.');
  });
}

void _lostAnswerTests() {
  for (final isCarriedOut in [true, false]) {
    test('a lost answer of a decision the server '
        '${isCarriedOut ? 'carried out' : 'did not get'}: the list is read '
        'again once connected', () async {
      final h = await DuplicatesHarness.opened();
      h.server
        ..carriesOutFailed = isCarriedOut
        ..errors[DuplicatesCall.dismiss] = NetworkException(
          'timeout',
          attemptsMade: 1,
        )
        ..held.add(DuplicatesCall.dismiss);
      h.setAside();
      h.goOffline();
      await h.release(DuplicatesCall.dismiss);
      expect(h.state.summed, 'm 1 of 5, 0 dismissed');
      expect(h.toasts.last, startsWith('The connection to the server failed'));
      expect(h.lists, hasLength(1));

      h.goOnline();
      await h.shows((_) => h.lists.length == 2);
      await h.showsSummed(
        isCarriedOut ? 'f 1 of 4, 1 dismissed' : 'm 1 of 5, 0 dismissed',
      );
    });
  }

  test('it is read from its first page, also where a further page had '
      'failed', () async {
    final h = await DuplicatesHarness.opened();
    await h.goTo('f');
    h.server
      ..errors[DuplicatesCall.list] = apiError(500, 'boom')
      ..errors[DuplicatesCall.dismiss] = NetworkException(
        'timeout',
        attemptsMade: 1,
      )
      ..carriesOutFailed = true;
    h.commands.pressNext();
    await h.shows((state) => state.moreStatus is ErrorStatus);
    h.commands.pressPrevious();
    h.setAside();
    h.goOffline();
    await h.decided();
    // Verified while offline, which reads nothing.
    await pumpEventQueue();
    expect(h.lists, hasLength(2));
    h.server.errors.clear();
    h.goOnline();
    await h.showsSummed('f 1 of 4, 1 dismissed');
    expect(h.lists.last, 'listDuplicates open null');
  });

  test('without having been offline it is read again as soon as the server is '
      'verified', () async {
    final h = await DuplicatesHarness.opened();
    h.server
      ..carriesOutFailed = true
      ..errors[DuplicatesCall.dismiss] = NetworkException(
        'timeout',
        attemptsMade: 1,
      )
      ..bindingVerified = false;
    h.setAside();
    await h.showsSummed('m 1 of 5, 0 dismissed');
    h.server.bindingVerified = true;
    await h.showsSummed('f 1 of 4, 1 dismissed');
  });
}

void _anyOrderTests() {
  test('whatever is pressed and refused, in the end the page shows the lists '
      'of the server', () async {
    final h = await DuplicatesHarness.opened();
    final random = Random(11);
    for (var step = 0; step < 150; step++) {
      h.server.errors.clear();
      if (random.nextInt(5) == 0) {
        h.server.errors[DuplicatesCall.dismiss] = apiError(409, 'busy');
      }
      switch (random.nextInt(7)) {
        case 0 || 1 when h.state.canDecide:
          h.state.filter == DuplicatePairStatus.open
              ? h.setAside()
              : h.restore();
        case 2 when h.toasts.contains('Marked as not duplicates'):
          h.pressUndo();
        case 3 || 4:
          h.commands.pressNext();
        case 5:
          h.commands.pressPrevious();
        case 6:
          h.commands.setFilter(h.state.filter.other);
      }
      expect(h.state.position ?? 0, lessThanOrEqualTo(h.state.count!));
      if (random.nextInt(3) == 0) await pumpEventQueue();
    }
    h.server.errors.clear();
    await pumpEventQueue();
    for (final _ in DuplicatePairStatus.values) {
      h.commands.setFilter(h.state.filter.other);
      final ids = h.server.idsOn(h.state.filter.name);
      await h.shows(
        (state) => ids.isEmpty
            ? state.status is EmptyStatus
            : state.pair?.id == ids.first,
      );
      final shown = [?h.state.pair?.id];
      while (h.state.canGoNext) {
        h.commands.pressNext();
        await h.shows((state) => state.moreStatus is ReadyStatus);
        shown.add(h.state.pair!.id);
      }
      expect(shown, ids);
      expect(h.state.count, ids.length);
    }
  });
}
