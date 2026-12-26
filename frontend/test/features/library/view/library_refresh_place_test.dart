import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';
import 'package:frontend/ui/design/select_button.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import 'library_page_stage.dart';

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
  headerButtons: spec.headerButtons,
  showsBell: spec.showsBell,
  actions: spec.actions,
  tools: spec.tools,
  select: spec.select,
  listValue: spec.listValue,
  body: spec.body,
);

void _placeTests() {
  for (final (tab, window) in [
    for (final tab in [MediaKind.artists, MediaKind.albums])
      for (final window in [compactWindow, wideWindow]) (tab, window),
  ]) {
    testWidgets('the refresh button stands left of Select and moves nothing on '
        'the ${tab.name}, ${window.width} wide', (tester) async {
      await showLibrary(tester, libraryState(tab: tab), window: window);
      final refresh = tester.getRect(find.byType(RefreshButton));
      final select = tester.getRect(find.byType(SelectButton));
      expect(refresh.right, lessThanOrEqualTo(select.left));
      expect(refresh.center.dy, closeTo(select.center.dy, 1));
      final whole = _drawn(tester);
      final spec = tester.widget<PageTemplate>(find.byType(PageTemplate)).spec;

      await showLibraryTemplate(tester, _withoutRefresh(spec), window: window);
      expect(find.byType(RefreshButton), findsNothing);
      final rest = _drawn(tester);

      expect(rest, isNotEmpty);
      expect(whole, containsAll(rest));
      expect(
        whole.where((part) => !rest.contains(part)),
        everyElement(anyOf(startsWith('button Refresh'), startsWith('<'))),
      );
    });
  }
}
