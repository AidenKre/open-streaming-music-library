import 'dart:async';
import 'dart:math' show Random;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/features/queue/viewmodel/queue_rows_window.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';

import 'queue_harness.dart';

const _tab = QueuePlacement.tab;
const _docked = QueuePlacement.docked;
const _player = QueuePlacement.player;

void main() {
  _anchorTests();
  _followTests();
  _orderTests();
  _placementTests();
  _manyStepsTests();
}

extension on QueueHarness {
  /// The list of [placement] shows the rows from [top], scrolled [offset] past
  /// its top, to [last].
  void scroll(
    String top,
    double offset, {
    required String last,
    QueuePlacement placement = _tab,
  }) {
    final state = listen(placement);
    commands(placement).reportTop(
      state.row(top).entryId,
      offset,
      lastEntryId: state.row(last).entryId,
    );
  }
}

void _anchorTests() {
  test('rows added before leave the reported entry where it stood', () async {
    final h = await QueueHarness.create(songs: 300);
    await h.play(at: 150);
    var state = await h.showsRead();
    expect(state.place, const QueuePlace(40, 0));
    h.scroll('Song 120', 12.5, last: 'Song 128');
    expect(h.listen().place, const QueuePlace(10, 12.5));
    h.commands().loadBefore();
    // Scrolled on while the page is read.
    h.scroll('Song 118', 3, last: 'Song 126');
    state = await h.shows((state) => state.rows.length > 101);
    expect(state.place, const QueuePlace(88, 3));
    expect(state.top, ('Song 118', 3.0));
  });

  test('a report that only moves the place tells nobody', () async {
    final h = await QueueHarness.create();
    await h.play(at: 5);
    await h.showsRead();
    final seen = <QueueState>[];
    h.container.listen(queueStateProvider(_tab), (_, state) => seen.add(state));
    h.scroll('Song 4', 7, last: 'Song 12');
    expect(h.listen().place, const QueuePlace(3, 7));
    expect(seen, isEmpty);
    h.scroll('Song 6', 7, last: 'Song 12');
    expect(seen.single.scrolledToCurrent, isFalse);
  });

  for (final isFailing in [false, true]) {
    final what = isFailing ? 'a failed read' : 'a page of rows';
    test('$what that came just before a report is told, once', () async {
      final h = await QueueHarness.create(songs: 300);
      await h.play(at: 150);
      final ids = (await h.showsRead()).entryIds;
      h.scroll('Song 120', 2, last: 'Song 128');
      h.facts.isFailing = isFailing;
      final commands = h.commands()..loadAfter();
      await h.container.pump();
      final seen = <QueueState>[];
      h.container.listen(
        queueStateProvider(_tab),
        (_, state) => seen.add(state),
      );
      // The answer has come, and nobody has read the state since.
      final reported = Completer<void>();
      h.container.listen(queueRowsWindowProvider(_tab), (_, _) {
        if (reported.isCompleted) return;
        reported.complete();
        commands.reportTop(ids[11], 5, lastEntryId: ids[19]);
      });
      await reported.future;
      await h.container.pump();
      final state = seen.single;
      expect(state.rows, hasLength(isFailing ? 101 : 181));
      expect(state.afterStatus is ErrorStatus, isFailing);
      expect(state.top, ('Song 121', 5.0));
    });
  }

  test('the place follows the reported entry through additions, removals and a '
      'shuffle, and goes to the one after it once it is gone', () async {
    final h = await QueueHarness.create(songs: 12);
    await h.play(at: 5, songs: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
    await h.showsRead();
    h.scroll('Song 8', 9, last: 'Song 10');

    await h.add([11, 12]);
    var state = await h.shows((state) => state.rows.length == 12);
    expect(state.place, const QueuePlace(9, 9));
    await h.remove(state.row('Song 2').entryId);
    state = await h.shows((state) => state.rows.length == 11);
    expect(state.place, const QueuePlace(8, 9));

    int id(int song) => state.row('Song $song').entryId;
    await h.reorder([
      for (final song in [1, 3, 4, 5, 11, 12, 10, 6, 9, 8, 7]) id(song),
    ]);
    state = await h.shows((state) => state.titles.last == 'Song 7');
    expect(state.place, const QueuePlace(9, 9));
    await h.remove(id(8));
    state = await h.shows((state) => state.rows.length == 10);
    expect(state.top, ('Song 7', 9.0));
    // None is after the last.
    await h.remove(id(7));
    state = await h.shows((state) => state.rows.length == 9);
    expect(state.top, ('Song 9', 9.0));
  });

  test('a shuffle that takes the reported entry far away reads the rows around '
      'it', () async {
    final h = await QueueHarness.create(songs: 300);
    await h.play(at: 10);
    final before = await h.showsRead();
    h.scroll('Song 30', 4, last: 'Song 38');
    final moved = before.row('Song 30').entryId;
    final ids = [...await h.order()]..remove(moved);
    await h.reorder([...ids.take(250), moved, ...ids.skip(250)]);
    final state = await h.shows((state) => state.titles.contains('Song 251'));
    expect(state.top, ('Song 30', 4.0));
    expect(state.titles.length, lessThan(120));
  });
}

void _followTests() {
  test('the list moves with the current track when that is in view', () async {
    final h = await QueueHarness.create();
    await h.play(at: 5);
    var state = await h.showsRead();
    expect(state.scrolledToCurrent, isTrue);
    final ids = state.entryIds;
    await h.moveTo(ids[5]);
    state = await h.shows((state) => state.row('Song 6').number == null);
    expect(state.place, const QueuePlace(5, 0));

    // The current one keeps its height on screen.
    h.scroll('Song 4', 6, last: 'Song 12');
    await h.moveTo(ids[6]);
    state = await h.shows((state) => state.row('Song 7').number == null);
    expect(state.place, const QueuePlace(4, 6));
    expect(state.scrolledToCurrent, isTrue);
    // Too near the start for that.
    await h.moveTo(ids[1]);
    state = await h.shows((state) => state.row('Song 3').number == 1);
    expect(state.place, const QueuePlace(0, 0));
  });

  test('the list stays when the current track is not in view', () async {
    final h = await QueueHarness.create();
    await h.play(at: 5);
    final ids = (await h.showsRead()).entryIds;
    // Song 5 is just above the first and song 4 just below the last.
    for (final (top, last, from, to) in const [
      ('Song 6', 'Song 9', 5, 6),
      ('Song 1', 'Song 5', 6, 7),
    ]) {
      h.scroll(top, 2, last: last);
      expect(h.listen().scrolledToCurrent, isFalse, reason: '$from');
      await h.moveTo(ids[to - 1]);
      final state = await h.shows(
        (state) => state.row('Song $to').number == null,
      );
      expect(state.top, (top, 2.0), reason: 'from $from');
    }
  });

  test(
    'a current track beyond the rows is read with those around it',
    () async {
      final h = await QueueHarness.create(songs: 300);
      await h.play(at: 20);
      await h.showsRead();
      h.scroll('Song 18', 5, last: 'Song 26');
      await h.moveTo((await h.order())[199]);
      final state = await h.shows((state) => state.titles.contains('Song 200'));
      expect(state.stretch, ('Song 160', 'Song 260', 101));
      expect(state.top, ('Song 198', 5.0));
      expect(state.scrolledToCurrent, isTrue);
    },
  );
}

void _orderTests() {
  test('a new order leaves the current track where it stands on screen, and as '
      'many rows around it as before', () async {
    final h = await QueueHarness.create(songs: 300);
    await h.play(at: 150);
    final inOrder = await h.order();
    await h.reorder([
      for (final song in [280, 10, 150]) inOrder[song - 1],
      for (final (index, id) in inOrder.indexed)
        if (!const [280, 10, 150].contains(index + 1)) id,
    ]);
    await h.shows((state) => state.titles.firstOrNull == 'Song 280');
    h.commands().loadAfter();
    await h.shows((state) => state.rows.length == 143);
    h.scroll('Song 280', 6, last: 'Song 5');

    await h.reorder(inOrder);
    final state = await h.shows((state) => state.titles.contains('Song 149'));
    expect(state.top, ('Song 148', 6.0));
    expect(state.scrolledToCurrent, isTrue);
    expect(state.stretch, ('Song 110', 'Song 290', 181));
  });

  test('an entry removed above does not move the list, also with the current '
      'track in view', () async {
    final h = await QueueHarness.create();
    await h.play(at: 9);
    var state = await h.showsRead();
    h.scroll('Song 6', 3, last: 'Song 14');
    for (final (gone, top) in const [
      ('Song 2', 'Song 6'),
      ('Song 7', 'Song 6'),
      ('Song 6', 'Song 8'),
    ]) {
      await h.remove(state.row(gone).entryId);
      state = await h.shows((state) => !state.titles.contains(gone));
      expect(state.top, (top, 3.0), reason: 'without $gone');
      expect(state.scrolledToCurrent, isTrue);
    }
  });
}

void _placementTests() {
  test('each place keeps its own rows and stands on its own', () async {
    final h = await QueueHarness.create(songs: 300);
    await h.play(at: 150);
    for (final placement in QueuePlacement.values) {
      await h.showsRead(placement);
    }
    h.scroll('Song 112', 1, last: 'Song 120');
    h.scroll('Song 160', 2, last: 'Song 168', placement: _docked);
    h.scroll('Song 155', 3, last: 'Song 160', placement: _player);
    h.commands(_docked).loadAfter();
    await h.shows((state) => state.rows.length > 101, placement: _docked);
    expect(h.listen(_docked).top, ('Song 160', 2.0));
    expect(h.listen().rows, hasLength(101));
    expect(h.listen().top, ('Song 112', 1.0));
    expect(h.listen(_player).rows, hasLength(60));
    expect(h.listen(_player).top, ('Song 155', 3.0));
  });

  test('the place of the tab and of the panel is kept while they are not '
      'shown, that of the full player until its page is closed', () async {
    final h = await QueueHarness.create(songs: 300);
    final pages = h.container.read(navigationCommandsProvider);
    await h.play(at: 150);
    pages.open(const OpenPlayer());
    for (final placement in QueuePlacement.values) {
      await h.showsRead(placement);
      h.scroll('Song 156', 8, last: 'Song 161', placement: placement);
      h.leave(placement);
    }
    await h.container.pump();
    // Changes that nobody sees.
    await h.moveTo((await h.order())[150]);
    await h.writeTitle(158, 'Other');
    await h.container.pump();
    for (final placement in QueuePlacement.values) {
      expect(h.isAlive(placement), isTrue, reason: placement.name);
      final state = await h.shows(
        (state) => state.titles.contains('Other'),
        placement: placement,
      );
      expect(state.top, ('Song 156', 8.0), reason: placement.name);
      h.leave(placement);
    }

    pages.close(
      h.container.read(navigationProvider).openPagesOf(ShellTab.home).single,
    );
    await h.container.pump();
    expect(
      [for (final placement in QueuePlacement.values) h.isAlive(placement)],
      [true, true, false],
    );
    expect((await h.showsRead(_player)).place, isNull);
  });

  test('nothing of a session is shown in the next one', () async {
    final h = await QueueHarness.create(songs: 300);
    await h.play(at: 150);
    await h.showsRead();
    h.commands().loadBefore();
    h.container.dispose();
    final next = await QueueHarness.create(songs: 3);
    expect(next.listen().rows, isEmpty);
    await next.play(at: 2);
    expect((await next.showsRead()).titles, ['Song 1', 'Song 2', 'Song 3']);
  });
}

void _manyStepsTests() {
  test('through many changes the rows are one stretch of the queue as it is '
      'stored, at the entry that was reported', () async {
    final h = await QueueHarness.create(songs: 250);
    await h.play(at: 100);
    await h.showsRead();
    final random = Random(5);
    for (var step = 0; step < 40; step++) {
      final shown = h.listen();
      final top = random.nextInt(shown.rows.length);
      final current = h.player.state.queue.currentItemId!;
      h.commands().reportTop(
        shown.entryIds[top],
        step.toDouble(),
        // Never with the current one in view, which would move the list.
        lastEntryId: shown.entryIds[top],
      );
      final ids = await h.order();
      final others = [...ids]..remove(current);
      var reported = shown.entryIds[top];
      switch (step % 5) {
        case 0:
          await h.add([1 + random.nextInt(250), 1 + random.nextInt(250)]);
        case 1:
          final at = random.nextInt(shown.rows.length);
          final gone = shown.entryIds[at];
          if (gone == current) continue;
          if (gone == reported) {
            reported =
                shown.entryIds[at + (at + 1 < shown.rows.length ? 1 : -1)];
          }
          await h.remove(gone);
        case 2:
          await h.reorder([current, ...others..shuffle(random)]);
        case 3:
          h.commands().loadBefore();
        case 4:
          h.commands().loadAfter();
      }
      final stored = await h.order();
      final state = await h.shows((state) {
        final from = stored.indexOf(state.entryIds.first);
        final stretch = stored.skip(from < 0 ? 0 : from);
        return '${state.entryIds}' ==
            '${stretch.take(state.rows.length).toList()}';
      });
      expect(
        state.entryIds[state.place!.index],
        reported,
        reason: 'step $step',
      );
      expect(state.place!.offset, step);
    }
  });
}
