import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/fake_covers.dart';
import '../../helpers/painted_parts.dart';
import '../../helpers/test_offline.dart';
import '../design/motion_stage.dart' show expectNoMoreFrames;
import '../design/page_stage.dart';
import 'cover_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _loadTests();
  _clockTests();
}

/// Shows a page on a compact window with a cover of each of [ids], one below
/// the other in rows of 100 pixels.
Future<void> _showPage(
  WidgetTester tester,
  FakeCovers covers,
  List<int?> ids, {
  bool motion = false,
}) {
  final offline = TestOffline(false);
  return PageStage(tester).show(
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
      child: page,
    ),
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

/// The page and all widgets on it that are built while [act] runs.
Future<List<Widget>> _buildsDuring(Future<void> Function() act) async {
  final built = <Widget>[];
  debugOnRebuildDirtyWidget = (element, _) {
    final isOnPage =
        element.widget is PageTemplate ||
        element.findAncestorWidgetOfExactType<PageTemplate>() != null;
    if (isOnPage) built.add(element.widget);
  };
  try {
    await act();
  } finally {
    debugOnRebuildDirtyWidget = null;
  }
  return built;
}

/// How many clocks run. A provider scope waits for each frame too, but asks for
/// none.
int _runningClocks(WidgetTester tester) =>
    tester.binding.transientCallbackCount -
    find.byType(UncontrolledProviderScope).evaluate().length;

void _clockTests() {
  testWidgets('the covers that load on a page share one clock; its frames '
      'paint only their places and build nothing, and it ends with the last '
      'of them', (tester) async {
    final covers = FakeCovers();
    final picture = stripes();
    await _showPage(tester, covers, [1, 2, 3, 4, null], motion: true);
    Future<void> threeFrames() async {
      for (var frame = 0; frame < 3; frame++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> expectMoving(List<int> ids) async {
      // The new picture is drawn first.
      await tester.pump();
      await tester.pump();
      expect(_runningClocks(tester), 1, reason: 'while $ids load');
      late List<int?> painted;
      final built = await _buildsDuring(() async {
        painted = await _coversPaintedDuring(tester, threeFrames);
      });
      expect(built, isEmpty, reason: 'while $ids load');
      expect(painted, unorderedEquals([...ids, ...ids, ...ids]));
    }

    covers.arrive(4, picture);
    // The scrollbar of the page fades out after a while, and then rests.
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(seconds: 1));
    await expectMoving([1, 2, 3]);

    covers.arrive(1, picture);
    await expectMoving([2, 3]);

    covers.fail(2);
    await expectMoving([3]);

    covers.arrive(3, picture);
    await tester.pump();
    await expectNoMoreFrames(tester);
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
