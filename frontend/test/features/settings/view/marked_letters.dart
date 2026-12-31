import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/view/matched_text.dart';

/// What the [MatchedText] in [element] paints behind its letters.
List<Path> stripsIn(Element element) {
  final canvas = TestRecordingCanvas();
  element.renderObject!.paint(
    TestRecordingPaintingContext(canvas),
    Offset.zero,
  );
  return [
    for (final RecordedInvocation(:invocation) in canvas.invocations)
      if (invocation.memberName == #drawPath)
        invocation.positionalArguments.first as Path,
  ];
}

/// The box of each letter in [element], from the start of its text.
List<Rect> letterBoxesIn(Element element) {
  final paragraph =
      find
              .descendant(
                of: find.byElementPredicate((it) => it == element),
                matching: find.byType(RichText),
              )
              .evaluate()
              .single
              .renderObject!
          as RenderParagraph;
  final toText = paragraph.getTransformTo(element.renderObject);
  return [
    for (final (index, _) in paragraph.text.toPlainText().split('').indexed)
      MatrixUtils.transformRect(
        toText,
        paragraph
            .getBoxesForSelection(
              TextSelection(baseOffset: index, extentOffset: index + 1),
            )
            .single
            .toRect(),
      ),
  ];
}

/// The letters on the page that lie on a strip, those of each text together.
List<String> markedLetters(WidgetTester tester) => [
  for (final element in find.byType(MatchedText).evaluate())
    if (stripsIn(element) case final strips when strips.isNotEmpty)
      [
        for (final (index, box) in letterBoxesIn(element).indexed)
          if (strips.any((strip) => strip.contains(box.center)))
            (element.widget as MatchedText).text[index],
      ].join(),
];
