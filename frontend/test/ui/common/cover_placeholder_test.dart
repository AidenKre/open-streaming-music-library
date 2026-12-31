import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../helpers/app_fonts.dart';
import '../design/print_piece.dart';

const _words = 'No cover';

void main() {
  setUpAll(loadAppFonts);

  _wordsTests();
  _drawingTests();
}

Future<void> _show(WidgetTester tester, double size, {double textScale = 1}) =>
    pumpPiece(
      tester,
      SizedBox.square(dimension: size, child: const CoverPlaceholder()),
      textScale: textScale,
      tokens: plainInks,
    );

void _wordsTests() {
  testWidgets("the place of a missing cover says 'No cover' from a width of "
      '100 pixels on, in its middle', (tester) async {
    for (final (size, hasWords) in [
      (48.0, false),
      (99.0, false),
      (100.0, true),
      (102.0, true),
      (300.0, true),
    ]) {
      await _show(tester, size);

      final lines = linesOf(tester, find.byType(CoverPlaceholder));
      expect(
        [for (final line in lines) line.text],
        [if (hasWords) _words],
        reason: '$size',
      );
      if (!hasWords) continue;
      final middle = lines.single.rect.center;
      expect(middle.dx, closeTo(size / 2, 0.6), reason: '$size');
      expect(middle.dy, closeTo(size / 2, 1.5), reason: '$size');
    }
  });

  testWidgets('the words stay in one line in the smallest place that has them, '
      'however large the system sets its text', (tester) async {
    for (final textScale in [1.3, 2.0]) {
      await _show(tester, 100, textScale: textScale);

      final line = linesOf(tester, find.byType(CoverPlaceholder)).single;
      expect(line.text, _words, reason: '$textScale');
      expect(line.rect.width, closeTo(93.6, 0.5), reason: '$textScale');
      expect(line.rect.left, greaterThanOrEqualTo(0), reason: '$textScale');
      expect(line.rect.right, lessThanOrEqualTo(100), reason: '$textScale');
    }
  });
}

void _drawingTests() {
  for (final size in [48.0, 100.0, 300.0]) {
    testWidgets('a place $size wide has a frame on its edges and is crossed '
        'from corner to corner', (tester) async {
      await _show(tester, size);
      expect(tester.getSize(find.byType(CoverPlaceholder)), Size.square(size));
      final painting = await paintingOf(tester);

      final frame = painting.boundsOf(yellowInk)!;
      expect(frame.left, closeTo(-3, 2.5));
      expect(frame.top, closeTo(-3, 2.5));
      expect(frame.right, closeTo(size + 3, 2.5));
      expect(frame.bottom, closeTo(size + 3, 2.5));

      // Around the points a quarter of the way in from each corner.
      for (final (x, y) in [(1, 1), (3, 1), (1, 3), (3, 3)]) {
        final quarter = Rect.fromCenter(
          center: Offset(x * size / 4, y * size / 4),
          width: size < 100 ? 12 : 20,
          height: size < 100 ? 12 : 20,
        );
        expect(
          painting.boundsOf(yellowInk, within: quarter),
          isNotNull,
          reason: 'the cross at $x, $y',
        );
      }
    });
  }

  for (final size in [100.0, 300.0]) {
    testWidgets('a place $size wide is bare between the frame and the cross, '
        'and the cross leaves out its words', (tester) async {
      await _show(tester, size);
      final painting = await paintingOf(tester);

      final between = Rect.fromCenter(
        center: Offset(size / 2, size * 0.22),
        width: size * 0.2,
        height: size * 0.12,
      );
      expect(painting.boundsOf(yellowInk, within: between), isNull);

      final words = linesOf(tester, find.byType(CoverPlaceholder)).single.rect;
      expect(painting.boundsOf(whiteInk, within: words), isNotNull);
      expect(painting.boundsOf(yellowInk, within: words), isNull);
    });
  }
}
