import 'dart:async';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../../helpers/queued_toasts.dart';
import '../../helpers/run_async_until.dart';
import 'queue_harness.dart';

const _player = QueuePlacement.player;

void main() {
  _rowCommandTests();
  _menuTests();
  _clearTests();
  _undoTests();
  _dockTests();
}

Future<List<ToastMessage>> _toasts(QueueHarness h, int count) async {
  await waitForEmission<int>(
    subscribe: (onValue) => h.container
        .listen(
          effectsQueueProvider,
          (_, queued) => onValue(queued.length),
          fireImmediately: true,
        )
        .close,
    matches: (queued) => queued >= count,
  );
  return queuedToasts(h.container);
}

/// Song 2 plays; [added] by hand come next, then songs 3 and 4.
Future<QueueHarness> _open({List<int> added = const []}) async {
  final h = await QueueHarness.create(songs: 4);
  await h.play(at: 2, added: added);
  await h.showsRead();
  return h;
}

ClearedQueue _cleared(int count) => ClearedQueue(
  sessionId: 5,
  entries: [for (var i = 0; i < count; i++) (itemId: 90 + i, uuid: 'u$i')],
);

void _rowCommandTests() {
  test('a tap and a removal go to the entry that was pressed, not to another '
      'of the same track, and never remove the current one', () async {
    final h = await _open(added: [3, 3]);
    final [first, second, _] = [
      for (final row in h.listen().rows)
        if (row.title == 'Song 3') row.entryId,
    ];
    final current = h.listen().row('Song 2').entryId;
    h.commands()
      ..tapRow(second)
      ..removeRow(first)
      ..removeRow(second)
      ..removeRow(current);
    expect(h.player.calls, [
      'skipTo $second',
      'remove $first',
      'remove $second',
    ]);
  });

  test('offline a tap on a row that cannot play reaches the player', () async {
    final h = await _open();
    h.goOffline();
    final state = await h.shows((state) => !state.rows.last.canPlay);
    h.commands().tapRow(state.entryIds.last);
    expect(h.player.calls, ['skipTo ${state.entryIds.last}']);
  });

  test(
    'a tap that finds nothing of the queue playable offline says so',
    () async {
      final h = await _open();
      h.goOffline();
      final state = await h.shows((state) => !state.rows.last.canPlay);
      h.player.canPlayEntries = false;
      h.commands().tapRow(state.entryIds.last);
      final [told] = await _toasts(h, 1);
      expect(told.message, 'Nothing here plays offline.');
    },
  );

  test('a tap or a removal that fails is told', () async {
    final h = await _open();
    h.player.entryError = StateError('refused');
    final last = h.listen().entryIds.last;
    h.commands().removeRow(last);
    final [failed] = await _toasts(h, 1);
    expect(failed.message, "Couldn't remove the track from the queue.");
    h.commands().tapRow(last);
    final [_, notStarted] = await _toasts(h, 2);
    expect(notStarted.message, "Couldn't start playback.");
    notStarted.action!.onPressed();
    expect(h.player.calls, ['remove $last', 'skipTo $last', 'skipTo $last']);
  });
}

void _menuTests() {
  test('a long press and a right-click open the menu of the entry where they '
      'were made', () async {
    final h = await _open(added: [3]);
    final [added, _] = [
      for (final row in h.listen().rows)
        if (row.title == 'Song 3') row.entryId,
    ];
    const anchor = Rect.fromLTWH(10, 20, 30, 40);
    const other = Rect.fromLTWH(1, 2, 3, 4);
    h.commands()
      ..longPressRow(added, anchor)
      ..rightClickRow(added, other)
      ..longPressRow(999, anchor);
    final subject = QueueEntrySubject(
      entryId: added,
      scope: await h.track(QueueHarness.uuidOf(3)),
    );
    expect(h.destinations, [
      OpenItemMenu(subject, anchor),
      OpenItemMenu(subject, other),
    ]);
  });
}

void _clearTests() {
  test(
    'Clear is offered while a track added by hand is still to come',
    () async {
      final h = await _open(added: [4]);
      expect(h.listen().canClear, isTrue);
      await h.moveTo(h.listen().entryIds[2]);
      await h.shows((state) => !state.canClear);
      h.commands().pressClear();
      expect(h.player.calls, isEmpty);
    },
  );

  test('the toast counts the cleared tracks', () async {
    for (final (count, message) in const [
      (1, '1 added track cleared.'),
      (5, '5 added tracks cleared.'),
    ]) {
      final h = await _open(added: [4]);
      h.player.clearAnswer = Future.value(_cleared(count));
      h.commands().pressClear();
      final [toast] = await _toasts(h, 1);
      expect(toast.message, message);
      expect(toast.action!.label, 'Undo');
    }
  });

  test('a press while Clear runs does nothing, and one after it clears '
      'again', () async {
    final h = await _open(added: [4]);
    final answer = Completer<ClearedQueue?>();
    h.player.clearAnswer = answer.future;
    h.commands()
      ..pressClear()
      ..pressClear();
    expect(h.player.calls, ['clear']);
    answer.complete(_cleared(1));
    await _toasts(h, 1);
    h.player.clearAnswer = Future.value(_cleared(2));
    h.commands().pressClear();
    await _toasts(h, 2);
    expect(h.player.calls, ['clear', 'clear']);
  });

  test('without a cleared track there is no toast, and a failure is told '
      'instead', () async {
    final h = await _open(added: [4]);
    h.commands().pressClear();
    h.player.clearAnswer = Future.error(StateError('refused'))..ignore();
    await turnsUntil(() {
      h.commands().pressClear();
      return h.player.calls.length == 2;
    }, reason: 'the end of the first Clear');
    final [toast] = await _toasts(h, 1);
    expect(toast, const ToastMessage("Couldn't clear the added tracks."));
  });
}

void _undoTests() {
  test('Undo puts back what Clear took, also after the page is gone', () async {
    final h = await _open(added: [4]);
    await h.showsRead(_player);
    final answer = Completer<ClearedQueue?>();
    h.player.clearAnswer = answer.future;
    h.commands(_player).pressClear();
    h.leave(_player);
    await h.container.pump();
    expect(h.isAlive(_player), isFalse);
    answer.complete(_cleared(2));
    final [toast] = await _toasts(h, 1);
    toast.action!.onPressed();
    expect(h.player.restored, [_cleared(2)]);
  });

  test('an Undo that fails is told', () async {
    final h = await _open(added: [4]);
    h.player
      ..clearAnswer = Future.value(_cleared(2))
      ..entryError = StateError('refused');
    h.commands().pressClear();
    final [toast] = await _toasts(h, 1);
    toast.action!.onPressed();
    expect(
      (await _toasts(h, 2)).last,
      const ToastMessage("Couldn't undo. The tracks stay cleared."),
    );
  });
}

void _dockTests() {
  test('the panel starts closed, and each press flips it for every '
      'place', () async {
    for (var launch = 0; launch < 2; launch++) {
      final h = await _open();
      bool isOpen() => h.container.read(queueDockedProvider);
      expect(isOpen(), isFalse);
      h.commands().toggleDocked();
      expect(isOpen(), isTrue);
      h.container.read(queueDockCommandsProvider).toggleDocked();
      expect(isOpen(), isFalse);
      h.commands().toggleDocked();
    }
  });
}
