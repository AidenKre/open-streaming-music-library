import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import 'stats_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _placeTests();
}

/// All that is drawn or can be pressed on the page, each with its place.
List<String> _drawn(WidgetTester tester) {
  final page = find.byType(PageTemplate);
  String placed(String what, Rect rect) => [
    what,
    for (final side in [rect.left, rect.top, rect.width, rect.height])
      side.toStringAsFixed(1),
  ].join(' ');
  return [
    for (final (:text, :rect) in linesOf(tester, page)) placed(text, rect),
    for (final (:name, :rect) in targetsOf(tester, page)) placed(name, rect),
  ];
}

/// [spec] with nothing in the place of its refresh button.
PageSpec _withoutRefresh(PageSpec spec) => PageSpec(
  title: spec.title,
  exit: spec.exit,
  awaitsList: spec.awaitsList,
  body: spec.body,
);

void _placeTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('the refresh button stands right after the title and moves '
        'nothing, ${window.width} wide', (tester) async {
      await showStats(tester, statsState(), window: window);
      final title = linesReading(tester, 'LISTENING STATS').first;
      final [refresh] = targetsNamed(tester, 'button Refresh');
      expect(refresh.left, inInclusiveRange(title.right, title.right + 30));
      expect(refresh.top, lessThan(title.center.dy));
      expect(refresh.bottom, greaterThan(title.center.dy));

      final whole = _drawn(tester);
      final spec = tester.widget<PageTemplate>(find.byType(PageTemplate)).spec;
      await showOnStatsStage(
        tester,
        PageTemplate(_withoutRefresh(spec)),
        window: window,
      );
      expect(find.byType(RefreshButton), findsNothing);
      final rest = _drawn(tester);

      expect(rest, isNotEmpty);
      expect(whole, containsAll(rest));
      expect(
        whole.where((part) => !rest.contains(part)),
        unorderedEquals([startsWith('button Refresh'), startsWith('<~>')]),
      );
    });
  }
}
