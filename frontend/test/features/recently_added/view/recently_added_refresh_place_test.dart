import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import 'recently_added_page_stage.dart';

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
  listValue: spec.listValue,
  body: spec.body,
);

void _placeTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('the refresh button stands right after the title and moves '
        'nothing, ${window.width} wide', (tester) async {
      for (final content in [overviewOf(), listOf(.albums)]) {
        await showAdded(tester, addedState(content: content), window: window);
        final [title, ...] = linesReading(tester, 'RECENTLY ADDED');
        final [refresh] = buttonsReading(tester, 'Refresh');
        expect(refresh.left, inInclusiveRange(title.right, title.right + 30));
        expect(refresh.top, lessThan(title.bottom));
        expect(refresh.bottom, greaterThan(title.top));

        final whole = _drawn(tester);
        final page = tester.widget<PageTemplate>(find.byType(PageTemplate));
        await showOnAddedStage(
          tester,
          PageTemplate(_withoutRefresh(page.spec)),
          window: window,
        );
        expect(find.byType(RefreshButton), findsNothing);
        final rest = _drawn(tester);
        expect(whole, containsAll(rest));
        expect(
          whole.where((part) => !rest.contains(part)),
          unorderedEquals([startsWith('button Refresh'), startsWith('<~>')]),
        );
      }
    });
  }
}
