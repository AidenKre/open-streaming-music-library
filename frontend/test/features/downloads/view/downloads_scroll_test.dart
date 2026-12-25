import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/job_row.dart';

import '../../../helpers/app_fonts.dart';
import 'downloads_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _scrollUpTests();
}

/// Waiting track [n], the first five with a title of two lines.
String _titleOf(int n) => n > 5
    ? 'Track $n'
    : 'Track $n (feat. The Lantern Coast Chamber Orchestra) '
          '[Live at the Harbour Hall, Remastered]';

/// How far down the titles of the rows in the window stand.
Map<String, double> _titlesSeen(WidgetTester tester) => {
  for (final row in tester.widgetList<JobRow>(find.byType(JobRow)))
    for (final title in find.text(row.title).hitTestable().evaluate())
      row.title: (title.renderObject! as RenderBox)
          .localToGlobal(Offset.zero)
          .dy,
};

void _scrollUpTests() {
  testWidgets('on a wide page the rows move by as much as one scrolls up after '
      'waiting tracks started further up', (tester) async {
    final queued = [
      for (var n = 1; n <= 60; n++) queuedRow('q$n', _titleOf(n)),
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
        active: [for (var n = 1; n <= 3; n++) activeRow('q$n', _titleOf(n))],
        queued: queued.skip(5).toList(),
      ),
    );

    const step = 40.0;
    var before = _titlesSeen(tester);
    expect(before, isNotEmpty);
    while (position.pixels > step) {
      position.jumpTo(position.pixels - step);
      await tester.pump();
      final now = _titlesSeen(tester);
      final moves = [
        for (final MapEntry(:key, :value) in now.entries)
          if (before[key] case final last?) value - last,
      ];
      expect(moves, isNotEmpty, reason: 'at ${position.pixels}');
      expect(
        moves,
        everyElement(closeTo(step, 0.1)),
        reason: 'at ${position.pixels}',
      );
      before = now;
    }
    expect(before.keys, contains(_titleOf(1)));
  });
}
