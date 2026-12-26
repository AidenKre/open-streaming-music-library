import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import 'duplicates_page_stage.dart';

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
  headerButtons: spec.headerButtons,
  showsBell: spec.showsBell,
  actions: spec.actions,
  listValue: spec.listValue,
  body: spec.body,
);

void _placeTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('the refresh button stands after the title and moves nothing, '
        '${window.width} wide', (tester) async {
      await showDuplicates(tester, width: window.width, height: window.height);
      final refresh = tester.getRect(find.byType(RefreshButton));
      final title = linesOf(
        tester,
        find.byType(PageTemplate),
      ).firstWhere((line) => line.text.startsWith('POSSIBLE')).rect;
      expect(refresh.left, greaterThanOrEqualTo(title.right - 1));
      final whole = _drawn(tester);
      final spec = tester.widget<PageTemplate>(find.byType(PageTemplate)).spec;

      await pumpOverStates(
        tester,
        PageTemplate(_withoutRefresh(spec)),
        surface: window,
        overrides: duplicatesFakes(duplicatesState(), copyState()),
      );
      expect(find.byType(RefreshButton), findsNothing);
      final rest = _drawn(tester);

      expect(rest, isNotEmpty);
      expect(whole, containsAll(rest));
    });
  }
}
