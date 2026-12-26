import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/job_row.dart';

import '../../../helpers/app_fonts.dart';
import 'downloads_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _scrollUpTests();
}

String _longTitle(int n) =>
    'Track $n (feat. The Lantern Coast Chamber Orchestra) '
    '[Live at the Harbour Hall, Remastered]';

/// How far down the titles of the rows in the window stand.
Map<String, double> _titlesSeen(WidgetTester tester) => {
  for (final row in tester.widgetList<JobRow>(find.byType(JobRow)))
    for (final title in find.text(row.title).hitTestable().evaluate())
      row.title: (title.renderObject! as RenderBox)
          .localToGlobal(Offset.zero)
          .dy,
};

/// The tracks that start while the list is scrolled down, and how many of them
/// are not over yet.
const _started = 5;
const _active = 3;

void _scrollUpTests() {
  for (final startedAreHigher in [true, false]) {
    final height = startedAreHigher ? 'higher' : 'lower';
    testWidgets('on a wide page the rows go down as one scrolls up, after '
        'tracks in $height rows than the others have started', (tester) async {
      String titleOf(int n) =>
          (n <= _started) == startedAreHigher ? _longTitle(n) : 'Track $n';
      final queued = [
        for (var n = 1; n <= 60; n++) queuedRow('q$n', titleOf(n)),
      ];
      await showDownloads(tester, downloadsState(queued: queued), width: 1280);
      tester.view.physicalSize = wideWindow;
      await tester.pump();
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      position.jumpTo(1500);
      await tester.pump();

      await changeDownloads(
        tester,
        downloadsState(
          active: [
            for (var n = 1; n <= _active; n++) activeRow('q$n', titleOf(n)),
          ],
          queued: queued.skip(_started).toList(),
        ),
      );
      await _expectSteadyToTop(tester, position);
      expect(_titlesSeen(tester), contains(titleOf(1)));
    });
  }
}

/// Scrolls up in small steps. In the step that finds out how high the rows
/// further up are, the others may move by less than it.
Future<void> _expectSteadyToTop(
  WidgetTester tester,
  ScrollPosition position,
) async {
  const step = 40.0;
  var before = _titlesSeen(tester);
  while (position.pixels > 0) {
    position.jumpTo(math.max(0, position.pixels - step));
    await tester.pump();
    final now = _titlesSeen(tester);
    final moves = [
      for (final MapEntry(key: title, value: top) in now.entries)
        if (before[title] case final last?) top - last,
    ];
    final where = 'at ${position.pixels}';
    expect(moves, isNotEmpty, reason: where);
    expect(
      moves,
      everyElement(inInclusiveRange(-0.1, step + 0.1)),
      reason: where,
    );
    before = now;
  }
}
