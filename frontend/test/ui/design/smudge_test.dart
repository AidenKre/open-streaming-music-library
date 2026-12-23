import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/smudge.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/contrast.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/painted_pixels.dart';
import 'print_stage.dart';

const _box = Rect.fromLTWH(20, 100, 350, 240);

Future<PaintedPixels> _painted(
  WidgetTester tester,
  Smudge smudge, {
  OsmlTokens tokens = OsmlTokens.dark,
}) async {
  await tester.pumpWidget(
    PrintStage(
      tokens: tokens,
      children: [Positioned.fromRect(rect: _box, child: smudge)],
    ),
  );
  return stagePixels(tester);
}

void main() {
  setUpAll(loadAppFonts);

  _shapeTests();
  _strengthTests();
}

void _shapeTests() {
  testWidgets('a smudge is a round patch in the middle of its box, as wide as '
      'the shorter side', (tester) async {
    useScreen(tester);
    final pixels = await _painted(tester, const Smudge());
    final ground = OsmlTokens.dark.color(.background);
    bool isPrinted(Color color) => colourDistance(color, ground) > 0.03;

    final printed = [
      for (final (:at, :color) in pixels.pixelsIn(_box.inflate(40)))
        if (isPrinted(color)) (at - _box.center).distance,
    ];
    // The last characters may stand a little outside the circle.
    expect(printed.reduce(max), lessThan(120 * 1.25));

    final bounds = pixels.boundsOf(_box.inflate(40), isPrinted)!;
    expect(bounds.width, inInclusiveRange(150, 260));
    expect(bounds.height, inInclusiveRange(150, 260));
  });
}

void _strengthTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('a smudge is faint, and a little stronger where it shimmers, '
        '$theme', (tester) async {
      useScreen(tester, pixelRatio: 3);
      final ground = tokens.color(.background);
      Future<double> strongest(Smudge smudge) async {
        final pixels = await _painted(tester, smudge, tokens: tokens);
        return pixels
            .coloursIn(_box)
            .map((color) => contrastRatio(color, ground))
            .reduce(max);
      }

      final still = await strongest(const Smudge());
      final shimmering = await strongest(const Smudge(phase: 0));

      expect(still, inInclusiveRange(1.2, 2));
      expect(shimmering, inInclusiveRange(still + 0.1, 3));
    });
  }
}
