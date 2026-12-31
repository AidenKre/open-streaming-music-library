import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player_viewmodel.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/features/queue/view/queue_current_track.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';

import '../../../helpers/fake_covers.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/run_async_until.dart';
import '../../../helpers/test_offline.dart';
import '../../../ui/common/cover_stage.dart' show CoverScope;
import '../queue_harness.dart';
import 'queue_stage.dart' show compactWindow;

/// The page over the real view model and a stored queue: what is on screen
/// stays there through each change.
void main() {
  _changeTests();
  _orderTests();
  _tabTests();
  _pressTests();
  _manyStepsTests();
  _rebuildTests();
}

/// The Queue tab over a queue of 'Song 1' to 'Song 90', which stands on 'Song
/// 40'.
class _HeldStage {
  _HeldStage._(this.tester, this.queue);

  final WidgetTester tester;
  final QueueHarness queue;

  /// Rises with each press on the shown tab.
  final toTopCount = ValueNotifier(0);

  static Future<_HeldStage> show(
    WidgetTester tester, {
    int songs = 90,
    int at = 40,
  }) async {
    final queue = await tester.runAsync(() async {
      final queue = await QueueHarness.create(songs: songs);
      await queue.play(at: at);
      await queue.showsRead();
      return queue;
    });
    final stage = _HeldStage._(tester, queue!);
    await stage.open();
    return stage;
  }

  Future<void> open() async {
    await pumpApp(
      tester,
      ValueListenableBuilder(
        valueListenable: toTopCount,
        builder: (_, count, page) =>
            PageFrameScope(toTopCount: count, child: page!),
        child: const QueuePage(),
      ),
      surface: compactWindow,
      wrap: (page, _) => UncontrolledProviderScope(
        container: queue.container,
        child: ProviderScope(
          overrides: [
            playerPositionProvider.overrideWithBuild((_, _) => .zero),
          ],
          child: CoverScope(
            covers: FakeCovers(),
            offline: TestOffline(false),
            child: osmlApp(.dark, page),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  /// Shows another page in the place of this one.
  Future<void> leave() =>
      pumpApp(tester, const SizedBox.shrink(), surface: compactWindow);

  ScrollPosition get _scroll =>
      Scrollable.of(tester.element(find.byType(QueueSection))).position;

  Future<void> scrollBy(double by) async {
    _scroll.jumpTo(_scroll.pixels + by);
    await tester.pump();
  }

  /// Does [change] and waits until its rows are drawn, looking at each frame:
  /// in all of them [held] has to stand where it was.
  Future<void> holds(Finder held, Future<void> Function() change) async {
    final top = tester.getTopLeft(held).dy;
    final before = _rows;
    await tester.runAsync(change);
    await runAsyncUntil(tester, () {
      expect(tester.getTopLeft(held).dy, closeTo(top, 0.1));
      return '$_rows' != '$before';
    }, reason: 'the change to be shown');
    expect(tester.getTopLeft(held).dy, closeTo(top, 0.1));
  }

  /// The numbers and entries of the rows of the state.
  List<(int?, int)> get _rows => [
    for (final row in queue.listen().rows) (row.number, row.entryId),
  ];

  /// The entry of the first row on screen that is no block of the current
  /// track.
  String get topEntry => tester
      .widgetList<TrackRow>(find.byType(TrackRow))
      .map((row) => row.id)
      .firstWhere((id) => tester.getBottomLeft(_entry(id)).dy > 0.1);

  Finder get topRow => _entry(topEntry);

  bool get showsCurrent => tester.any(_current.hitTestable());

  /// The entries in play order.
  Future<List<int>> get order async => [...await queue.order()];
}

/// The row to come, or that has played, of the entry [id].
Finder _entry(String id) =>
    find.byWidgetPredicate((widget) => widget is TrackRow && widget.id == id);

/// The current track in its block.
final _current = find.byType(QueueCurrentTrack);

void _changeTests() {
  testWidgets('when tracks are added above the row at the top of the screen, '
      'and when one above it is taken out, it stays where it is', (
    tester,
  ) async {
    final stage = await _HeldStage.show(tester);
    await stage.scrollBy(513.4);
    expect(stage.showsCurrent, isFalse);
    final top = stage.topRow;

    // Tracks added by hand come right after the current one, with a heading.
    await stage.holds(top, () => stage.queue.add([3, 2, 1]));
    await stage.holds(top, () async {
      await stage.queue.remove((await stage.order)[20]);
    });
    await stage.holds(top, () async {
      await stage.queue.remove((await stage.order)[41]);
    });
    await teardownTree(tester);
  });
}

void _orderTests() {
  testWidgets('when the queue is put in another order, the current track stays '
      'where it is while it is in view', (tester) async {
    final stage = await _HeldStage.show(tester);
    await stage.scrollBy(-130.6);
    expect(stage.showsCurrent, isTrue);
    await stage.holds(_current, () async {
      final order = await stage.order;
      final current = order.removeAt(39);
      await stage.queue.reorder([
        ...order.reversed.take(50),
        current,
        ...order.reversed.skip(50),
      ]);
    });
    await teardownTree(tester);
  });

  testWidgets('when it is not in view, the row at the top does', (
    tester,
  ) async {
    final stage = await _HeldStage.show(tester);
    await stage.scrollBy(613.4);
    expect(stage.showsCurrent, isFalse);
    await stage.holds(stage.topRow, () async {
      final order = await stage.order;
      await stage.queue.reorder([
        ...order.take(40),
        ...order.skip(50).take(15),
        ...order.skip(40).take(10),
        ...order.skip(65),
      ]);
    });
    await teardownTree(tester);
  });
}

void _tabTests() {
  testWidgets('after another tab the same row is at the same place, also when '
      'the queue has changed meanwhile', (tester) async {
    final stage = await _HeldStage.show(tester);
    await stage.scrollBy(513.4);
    final row = stage.topRow;
    final top = tester.getTopLeft(row).dy;

    await stage.leave();
    await stage.open();
    expect(tester.getTopLeft(row).dy, closeTo(top, 0.1));

    await stage.leave();
    await tester.runAsync(() => stage.queue.add([5, 6]));
    await runAsyncUntil(
      tester,
      () => stage.queue.listen().headingTexts.any(
        (heading) => heading.$1 == 'Added by you (2)',
      ),
      reason: 'the view model to have the added tracks',
    );
    await stage.open();
    expect(tester.getTopLeft(row).dy, closeTo(top, 0.1));
    await teardownTree(tester);
  });
}

void _pressTests() {
  testWidgets('a press on the tab of a queue of 200 songs ends at the title, '
      'also once the rows before are read', (tester) async {
    final stage = await _HeldStage.show(tester, songs: 200, at: 150);
    expect(stage._scroll.pixels, greaterThan(0));

    stage.toTopCount.value++;
    await tester.pump();
    await runAsyncUntil(tester, () {
      final state = stage.queue.listen();
      return state.rows.first.title == 'Song 1' &&
          state.beforeStatus == const ReadyStatus();
    }, reason: 'all rows before to be read');
    await tester.pump();
    await tester.pump();

    expect(stage._scroll.pixels, 0);
    expect(find.byType(Display).hitTestable(), findsOneWidget);
    await teardownTree(tester);
  });
}

void _manyStepsTests() {
  testWidgets('through many changes and scrolls in between, what is held stays '
      'each time', (tester) async {
    final stage = await _HeldStage.show(tester);
    final random = Random(5);
    for (var step = 0; step < 12; step++) {
      await stage.scrollBy(random.nextInt(700) - 300 + 0.5);
      final order = (await tester.runAsync(() => stage.order))!;
      final at = order.indexOf(stage.queue.player.state.queue.currentItemId!);
      switch (step % 3) {
        case 0:
          await stage.holds(
            stage.showsCurrent ? _current : stage.topRow,
            () => stage.queue.add([1 + random.nextInt(90)]),
          );
        case 1:
          final played = order.take(at).where((id) => '$id' != stage.topEntry);
          await stage.holds(
            stage.topRow,
            () => stage.queue.remove(
              played.elementAt(random.nextInt(played.length)),
            ),
          );
        case _:
          // Only what plays keeps its place among the rest.
          await stage.holds(
            stage.showsCurrent ? _current : stage.topRow,
            () => stage.queue.reorder([
              ...order.take(at + 1),
              ...order.skip(at + 1).toList()..shuffle(random),
            ]),
          );
      }
    }
    await teardownTree(tester);
  });
}

void _rebuildTests() {
  testWidgets('the list is built no second time when the current track leaves '
      'the screen and comes back', (tester) async {
    final stage = await _HeldStage.show(tester);
    await tester.pump();
    Widget list() => tester.widget(find.byType(SliverVariedExtentList));
    final built = {list()};

    for (final (by, showsCurrent) in const [(800.5, false), (-800.5, true)]) {
      await stage.scrollBy(by);
      await tester.pump();
      expect(stage.showsCurrent, showsCurrent);
      built.add(list());
    }

    expect(built, hasLength(1));
    await teardownTree(tester);
  });

  testWidgets('a window of another width, after scrolls that built nothing, '
      'keeps the row at the top', (tester) async {
    final stage = await _HeldStage.show(tester);
    await stage.scrollBy(513.4);
    await stage.scrollBy(207.3);
    final row = stage.topRow;
    final top = tester.getTopLeft(row).dy;

    tester.view.physicalSize = Size(700, compactWindow.height);
    await tester.pump();
    await tester.pump();

    expect(tester.getTopLeft(row).dy, closeTo(top, 0.1));
    await teardownTree(tester);
  });
}
