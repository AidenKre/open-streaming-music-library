import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/rule.dart';

import '../../helpers/app_fonts.dart';
import 'print_piece.dart';

bool _cyan(int red, int green, int blue) => red < 60 && green > 90 && blue > 90;
bool _yellow(int red, int green, int blue) =>
    red > 90 && green > 90 && blue < 60;

/// Whether nothing of the rule stands [x] pixels from its left edge.
bool _isBare(Painting painting, double x) => [
  for (var y = -2.0; y < 14; y++) painting.colorAt(Offset(x, y)),
].every((color) => color == const Color(0xFF000000));

/// The longest run of neighbouring bare pixel columns between the ends of a
/// rule that is [width] wide.
int _longestGap(Painting painting, double width) {
  var (longest, run) = (0, 0);
  for (var x = 6.0; x < width - 6; x++) {
    run = _isBare(painting, x) ? run + 1 : 0;
    longest = max(longest, run);
  }
  return longest;
}

Future<Painting> _paint(
  WidgetTester tester,
  Rule rule, {
  double width = 300,
}) async {
  await pumpPiece(tester, rule, width: width, tokens: plainInks);
  return paintingOf(tester);
}

void main() {
  setUpAll(loadAppFonts);

  _lineTests();
  _changeTests();
}

void _lineTests() {
  testWidgets('a rule goes from edge to edge at every width in the middle '
      'of its height, and a long one is broken', (tester) async {
    for (final width in [47.0, 300.0, 358.0]) {
      final painting = await _paint(tester, const Rule(), width: width);

      expect(tester.getSize(find.byType(Rule)), Size(width, 12));
      final line = painting.boundsOf(_cyan)!;
      expect(line.left, closeTo(0, 9), reason: '$width');
      expect(line.right, closeTo(width, 9), reason: '$width');
      expect(line.top, greaterThanOrEqualTo(-1), reason: '$width');
      expect(line.bottom, lessThanOrEqualTo(13), reason: '$width');

      final middle = painting.boundsOf(
        _cyan,
        within: Rect.fromLTRB(-5, 3, width + 5, 9),
      );
      expect(middle!.width, greaterThan(width - 18), reason: '$width');
      if (width >= 300) {
        // Between two marks that both stand there is less.
        expect(
          _longestGap(painting, width),
          greaterThanOrEqualTo(6),
          reason: '$width',
        );
      }
    }
  });
}

void _changeTests() {
  testWidgets('a rule whose colour or seed changes is painted as a new one '
      'is', (tester) async {
    final first = await _paint(tester, const Rule());

    final coloured = await _paint(tester, const Rule(color: .borderStrong));
    expect(coloured.boundsOf(_yellow), isNotNull);
    expect(coloured.boundsOf(_cyan), isNull);

    final reseeded = await _paint(tester, const Rule(seed: 5));
    expect(reseeded.looksLike(first), isFalse);
    await tester.pumpWidget(const SizedBox());
    expect(
      (await _paint(tester, const Rule(seed: 5))).looksLike(reseeded),
      isTrue,
    );
  });
}
