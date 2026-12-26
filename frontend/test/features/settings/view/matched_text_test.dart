import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/view/matched_text.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/print_piece.dart';
import 'marked_letters.dart';

void main() {
  setUpAll(loadAppFonts);

  _stripTests();
}

final _text = find.byType(MatchedText);

Future<void> _show(
  WidgetTester tester,
  String searched, {
  double width = 400,
  double textScale = 1,
}) => pumpPiece(
  tester,
  MatchedText(
    'New downloads only',
    searched: searched,
    step: .body,
    ink: .textMuted,
  ),
  width: width,
  textScale: textScale,
);

/// Whether [strip] is a straight box, as a selected text has.
bool _isStraight(Path strip) {
  final corners = strip.getBounds().deflate(0.05);
  return [
    corners.topLeft,
    corners.topRight,
    corners.bottomLeft,
    corners.bottomRight,
  ].every(strip.contains);
}

void _stripTests() {
  testWidgets('the letters that were found lie on a strip that is cut by hand '
      'and reaches a little past them, also when they change', (tester) async {
    for (final (searched, from, to, textScale) in const [
      ('DOWN', 4, 7, 1.0),
      ('only', 14, 17, 1.3),
    ]) {
      await _show(tester, searched, textScale: textScale);
      final element = _text.evaluate().single;
      final boxes = letterBoxesIn(element);
      final letters = boxes[from].expandToInclude(boxes[to]);

      final strip = stripsIn(element).single;
      final bounds = strip.getBounds();
      for (final (past, side) in [
        (letters.left - bounds.left, 'left'),
        (letters.top - bounds.top, 'top'),
        (bounds.right - letters.right, 'right'),
        (bounds.bottom - letters.bottom, 'bottom'),
      ]) {
        expect(past, inInclusiveRange(0.4, 1.6), reason: '$searched, $side');
      }
      expect(_isStraight(strip), isFalse, reason: searched);
    }
  });

  testWidgets('letters that go on in the next line have a strip in each', (
    tester,
  ) async {
    await _show(tester, 'loads only', width: 130);
    final element = _text.evaluate().single;
    final boxes = letterBoxesIn(element);
    expect(boxes[14].top, greaterThan(boxes[12].bottom - 1));

    final [first, second] = stripsIn(element);
    expect(first.contains(boxes[8].center), isTrue);
    expect(first.contains(boxes[12].center), isTrue);
    expect(first.contains(boxes[7].center), isFalse);
    expect(second.contains(boxes[14].center), isTrue);
    expect(second.contains(boxes[17].center), isTrue);
  });
}
