import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import '../../../ui/shell/sample_app_frame.dart';
import 'upload_review_page_stage.dart';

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
  tonerPatch: spec.tonerPatch,
  exit: spec.exit,
  headerButtons: spec.headerButtons,
  bottomSlot: spec.bottomSlot,
  listValue: spec.listValue,
  body: spec.body,
);

void _placeTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('the refresh button moves no drawn part of the review, '
        '${window.width} wide', (tester) async {
      late PageSpec spec;
      var whole = <String>[];
      var rest = <String>[];
      await drawInSampleFrame(
        tester,
        reviewPageUnderTest(),
        page: 'upload_review',
        name: 'refresh',
        windows: [window],
        overrides: reviewFakes(reviewState()),
        expectDrawn: (_) {
          spec = tester.widget<PageTemplate>(find.byType(PageTemplate)).spec;
          expect(find.byType(RefreshButton), findsOneWidget);
          whole = _drawn(tester);
        },
      );
      await drawInSampleFrame(
        tester,
        Builder(builder: (_) => PageTemplate(_withoutRefresh(spec))),
        page: 'upload_review',
        name: 'no_refresh',
        windows: [window],
        overrides: reviewFakes(reviewState()),
        expectDrawn: (_) => rest = _drawn(tester),
      );

      expect(rest, isNotEmpty);
      expect(whole, containsAll(rest));
      expect(
        whole.where((part) => !rest.contains(part)),
        everyElement(anyOf(startsWith('button Refresh'), startsWith('<'))),
      );
    });
  }
}
