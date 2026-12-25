import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/shell/app_frame.dart';

import 'approved_places.dart' show approvedLetterTolerance;
import 'print_piece.dart' show linesOf, targetsOf;

final _app = find.byType(AppFrame);

/// The places of the lines that read [text], from the top.
List<Rect> linesReading(WidgetTester tester, String text) => [
  for (final line in linesOf(tester, _app))
    if (line.text == text) line.rect,
];

/// Checks that each of [buttons], by its spoken name, has the middle and the
/// width that an approved page gives it. The place that takes a press may be
/// higher than its frame.
void expectButtonsAt(WidgetTester tester, Map<String, Rect> buttons) {
  final targets = targetsOf(tester, _app);
  for (final MapEntry(key: name, value: approved) in buttons.entries) {
    final places = [
      for (final target in targets)
        if (target.name == 'button $name')
          Rect.fromCenter(
            center: target.rect.center,
            width: target.rect.width,
            height: approved.height,
          ),
    ];
    expect(
      places,
      contains(
        rectMoreOrLessEquals(approved, epsilon: approvedLetterTolerance),
      ),
      reason: name,
    );
  }
}

/// Checks that a line that reads each of [texts] begins where an approved page
/// has it.
void expectTextsAt(WidgetTester tester, Map<String, Offset> texts) {
  for (final MapEntry(key: text, value: approved) in texts.entries) {
    expect(
      [for (final line in linesReading(tester, text)) line.topLeft],
      contains(
        offsetMoreOrLessEquals(approved, epsilon: approvedLetterTolerance),
      ),
      reason: text,
    );
  }
}
