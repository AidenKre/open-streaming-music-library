import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/shell/app_frame.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/fake_covers.dart';
import '../../helpers/held_prints.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/painted_parts.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/test_offline.dart';
import '../design/motion_stage.dart' show expectNoMoreFrames;
import '../design/page_stage.dart';
import 'cover_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _loadTests();
  _clockTests();
  _printTests();
}

/// Shows a page with a cover of each of [ids], one below the other in rows of
/// 100 pixels. It fills a compact window, unless there are covers [around] it:
/// then it stands in the app frame of a wide one. With [prints] the covers are
/// printed, and those hold them back.
Future<void> _showPage(
  WidgetTester tester,
  FakeCovers covers,
  List<int?> ids, {
  bool motion = false,
  _CoversInFrame? around,
  HeldPrints? prints,
}) {
  final offline = TestOffline(false);
  final size = around == null ? compactWindow : wideWindow;
  return PageStage(tester, size: size).show(
    PageSpec(
      body: [
        SliverFixedExtentList.builder(
          itemCount: ids.length,
          itemExtent: 100,
          itemBuilder: (_, row) => Align(
            alignment: Alignment.topLeft,
            child: SizedBox.square(
              dimension: 80,
              child: Cover(ids[row], seed: row),
            ),
          ),
        ),
      ],
    ),
    frame: (page) => CoverScope(
      covers: covers,
      offline: offline,
      motion: motion,
      style: prints == null ? .plain : .asciiFullColor,
      prints: prints?.run ?? printHere,
      child: around == null ? page : _framed(page, around),
    ),
  );
}

/// The ids of the covers in the parts of the app frame that stand beside the
/// page.
typedef _CoversInFrame = ({int bar, int queue});

/// [page] in the app frame, with the queue docked beside it.
Widget _framed(Widget page, _CoversInFrame around) {
  Widget cover(int id) =>
      Center(child: SizedBox.square(dimension: 48, child: Cover(id)));
  return AppFrame(
    tab: .home,
    onSelectTab: (_) {},
    markLettering: 'north radio',
    markLabel: 'The North Radio',
    miniPlayer: (_, _) => const SizedBox.shrink(),
    playerControls: (_, _) => cover(around.bar),
    onOpenPlayer: () {},
    onPressNowPlaying: () {},
    onPressQueue: () {},
    isQueueOpen: true,
    dockedQueue: cover(around.queue),
    onAskForQueue: () {},
    onQueuePlaceChanged: (_) {},
    onBottomHeightChanged: (_) {},
    child: page,
  );
}

void _loadTests() {
  testWidgets('a page of covers loads those in sight and one screen ahead, and '
      'further ones when it is scrolled', (tester) async {
    final covers = FakeCovers();
    await _showPage(tester, covers, [for (var id = 1; id <= 60; id++) id]);

    // Two windows of 844 pixels show a part of 17 rows.
    expect(covers.loadedIds, [for (var id = 1; id <= 17; id++) id]);

    Scrollable.of(tester.element(coverOf(1))).position.jumpTo(500);
    await tester.pump();

    expect(covers.loadedIds, [for (var id = 1; id <= 22; id++) id]);
  });
}

/// The ids of the covers of which something is painted while [act] runs, once
/// for each time. What is painted outside of them stands as -1.
Future<List<int?>> _coversPaintedDuring(
  WidgetTester tester,
  Future<void> Function() act,
) async {
  final painted = await partsPaintedDuring(act);
  final covers = {
    for (final element in find.byType(Cover).evaluate())
      element.renderObject!: (element.widget as Cover).coverArtId,
  };
  return [
    for (final part in painted)
      covers.entries
          .firstWhere(
            (cover) => isWithin(part, cover.key),
            orElse: () => MapEntry(part, -1),
          )
          .value,
  ];
}

/// Whether [element] is the page or the app frame, or in one of them.
bool _isInApp(Element element) =>
    element.widget is PageTemplate ||
    element.widget is AppFrame ||
    element.findAncestorWidgetOfExactType<PageTemplate>() != null ||
    element.findAncestorWidgetOfExactType<AppFrame>() != null;

/// How many clocks run. A provider scope waits for each frame too, but asks for
/// none.
int _runningClocks(WidgetTester tester) =>
    tester.binding.transientCallbackCount -
    find.byType(UncontrolledProviderScope).evaluate().length;

/// Checks that one clock runs, and that each of its frames paints the covers of
/// [ids] and nothing else, and builds nothing.
Future<void> _expectMoving(WidgetTester tester, List<int> ids) async {
  // The new picture is drawn first.
  await tester.pump();
  await tester.pump();
  expect(_runningClocks(tester), 1, reason: 'while $ids load');
  late List<int?> painted;
  final built = await widgetsBuiltDuring(() async {
    painted = await _coversPaintedDuring(tester, () async {
      for (var frame = 0; frame < 3; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    });
  }, where: _isInApp);
  expect(built, isEmpty, reason: 'while $ids load');
  expect(painted, unorderedEquals([...ids, ...ids, ...ids]));
}

void _printTests() {
  testWidgets('while a print is held back the page scrolls and its covers '
      'shimmer; then those still there are printed, and none that were '
      'scrolled away', (tester) async {
    final prints = HeldPrints();
    final picture = stripes();
    final covers = FakeCovers(
      ready: {for (var id = 1; id <= 60; id++) id: picture},
    );
    await _showPage(tester, covers, [
      for (var id = 1; id <= 60; id++) id,
    ], prints: prints);
    await runAsyncUntil(
      tester,
      () => prints.jobs.isNotEmpty,
      reason: 'the first print to begin',
    );

    Scrollable.of(tester.element(coverOf(1))).position.jumpTo(2000);
    await tester.pump();
    for (final id in [21, 25, 28]) {
      expect(coverOf(id).hitTestable(), findsOne);
      expect(lookOf(tester, coverOf(id)), {CoverLook.shimmer});
    }

    // One window of 844 pixels above the first in sight, 21, is kept too.
    final kept = [for (var id = 12; id <= 22; id++) id];
    for (final id in kept) {
      prints.finish(const Color(0xFF00FF00));
      await runAsyncUntil(
        tester,
        () => prints.seeds.last == id,
        reason: 'cover $id to be printed',
      );
    }
    expect(prints.seeds, [1, ...kept]);
    await runAsyncUntil(
      tester,
      () => pictureIn(tester, coverOf(21)) != null,
      reason: 'the print of cover 21 to appear',
    );
    expect(lookOf(tester, coverOf(22)), {CoverLook.shimmer});
  });
}

void _clockTests() {
  const inFrame = (bar: 5, queue: 6);
  for (final (where, around) in [
    ('on a page', null),
    ('on a page, in the bar and in the docked queue', inFrame),
  ]) {
    testWidgets('the covers that load $where share one clock; its frames paint '
        'only their places and build nothing, and it ends with the last of '
        'them', (tester) async {
      final covers = FakeCovers();
      final picture = stripes();
      await _showPage(
        tester,
        covers,
        [1, 2, 3, 4, null],
        motion: true,
        around: around,
      );

      covers.arrive(4, picture);
      // The scrollbar of the page fades out after a while, and then rests.
      await tester.pump(const Duration(seconds: 3));
      await tester.pump(const Duration(seconds: 1));
      final loading = [
        1,
        2,
        3,
        if (around != null) ...[around.bar, around.queue],
      ];
      await _expectMoving(tester, loading);

      covers.fail(2);
      loading.remove(2);
      await _expectMoving(tester, loading);

      while (loading.isNotEmpty) {
        covers.arrive(loading.removeAt(0), picture);
        if (loading.isNotEmpty) await _expectMoving(tester, loading);
      }
      await tester.pump();
      await expectNoMoreFrames(tester);
    });
  }

  testWidgets('the covers that load in a panel share one clock', (
    tester,
  ) async {
    await tester.pumpWidget(
      CoverScope(
        covers: FakeCovers(),
        offline: TestOffline(false),
        motion: true,
        child: osmlApp(OsmlTokens.dark, const PageTemplate(PageSpec(body: []))),
      ),
    );
    unawaited(
      showPanel<void>(
        tester.element(find.byType(PageTemplate)),
        builder: (_) => Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final id in [1, 2, 3])
              SizedBox.square(dimension: 60, child: Cover(id)),
          ],
        ),
      ),
    );
    // Past the transition, which has a clock too.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();

    for (final id in [1, 2, 3]) {
      expect(lookOf(tester, coverOf(id)), {CoverLook.shimmer});
    }
    expect(_runningClocks(tester), 1);
  });

  testWidgets('a cover that loads stands still, without a frame, where motion '
      'is not allowed', (tester) async {
    await _showPage(tester, FakeCovers(), [1, 2]);
    await tester.pumpAndSettle();

    expect(lookOf(tester, coverOf(1)), {CoverLook.shimmer});
    expect(_runningClocks(tester), 0);
    final painted = await _coversPaintedDuring(
      tester,
      () => tester.pump(const Duration(milliseconds: 700)),
    );
    expect(painted, isEmpty);
  });
}
