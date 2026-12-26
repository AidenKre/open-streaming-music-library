import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/contrast.dart';
import 'package:frontend/ui/design/smudge.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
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
  _ownPrintTests();
}

void _shapeTests() {
  testWidgets(
    'a smudge fills a square in the middle of its box, as wide as the '
    'shorter side, heavier in the middle than in the corners',
    (tester) async {
      useScreen(tester);
      final pixels = await _painted(tester, const Smudge(shape: .emptyPage));
      final ground = OsmlTokens.dark.color(.background);
      bool isPrinted(Color color) => colourDistance(color, ground) > 0.03;
      final square = Rect.fromCircle(center: _box.center, radius: 120);

      final bounds = pixels.boundsOf(_box.inflate(40), isPrinted)!;
      expect(bounds.width, inInclusiveRange(200, 246));
      expect(bounds.height, inInclusiveRange(200, 246));
      // The outermost characters may stand a little outside the square.
      expect(square.inflate(3).expandToInclude(bounds), square.inflate(3));

      final middle = pixels.inkOn(
        ground,
        Rect.fromCircle(center: _box.center, radius: 60),
      );
      const corner = Size.square(34);
      for (final (name, at) in [
        ('top left', square.topLeft),
        ('top right', square.topRight - const Offset(34, 0)),
        ('bottom left', square.bottomLeft - const Offset(0, 34)),
        ('bottom right', square.bottomRight - const Offset(34, 34)),
      ]) {
        final ink = pixels.inkOn(ground, at & corner);
        expect(ink, greaterThan(0), reason: name);
        expect(ink, lessThan(middle / 2), reason: name);
      }
    },
  );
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

      final still = await strongest(const Smudge(shape: .emptyPage));
      final shimmering = await strongest(
        const Smudge(shape: .emptyPage, phase: 0),
      );

      expect(still, inInclusiveRange(1.2, 2));
      expect(shimmering, inInclusiveRange(still + 0.1, 3));
    });
  }
}

void _ownPrintTests() {
  testWidgets('a smudge that gets another shape is printed anew, each shape '
      'unlike the others', (tester) async {
    useScreen(tester);
    final prints = <SmudgeShape, List<int>>{};
    for (final shape in SmudgeShape.values) {
      final pixels = await _painted(tester, Smudge(shape: shape));
      final print = pixels.bytesIn(_box);
      for (final MapEntry(key: other, value: earlier) in prints.entries) {
        expect(
          listEquals(print, earlier),
          isFalse,
          reason: '${shape.name} and ${other.name}',
        );
      }
      prints[shape] = print;
    }
  });
}
