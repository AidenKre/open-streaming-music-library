import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Iterable<RenderParagraph> _paragraphsIn(WidgetTester tester, Finder part) =>
    tester.renderObjectList<RenderParagraph>(
      find.descendant(of: part, matching: find.byType(RichText)),
    );

/// The characters set as text in [part], in the order of its widgets and
/// without spaces. One that is printed twice is in it twice.
String typedIn(WidgetTester tester, Finder part) => [
  for (final paragraph in _paragraphsIn(tester, part))
    paragraph.text.toPlainText(includeSemanticsLabels: false),
].join().replaceAll(' ', '');

/// How large each text in [part] is laid out, in the order of its widgets.
List<Size> textSizesIn(WidgetTester tester, Finder part) => [
  for (final paragraph in _paragraphsIn(tester, part)) paragraph.size,
];

/// How each text in [part] is set, in the order of its widgets.
List<TextStyle> textStylesIn(WidgetTester tester, Finder part) => [
  for (final paragraph in _paragraphsIn(tester, part)) paragraph.text.style!,
];

/// What a screen reader says for each thing it stops at, in its order.
List<String> spokenLabels(WidgetTester tester) => [
  for (final node in tester.semantics.simulatedAccessibilityTraversal())
    node.label,
];

/// The one thing a screen reader calls [label].
SemanticsNode spokenNode(String label) =>
    find.semantics.byLabel(label).evaluate().single;

/// What a screen reader calls [label], where a press meets it, the first of
/// them.
Finder spokenPart(String label) =>
    find.bySemanticsLabel(label).hitTestable().first;

/// Every screen shown from here on in this test has its text at [scale].
void setTextScale(WidgetTester tester, double scale) {
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}
