import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/toner_patch.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import 'print_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _roundTests();
  _cornerTests();
  _slideTests();
}

void _roundTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('a round patch fills its box in both inks and thins out from '
        'the middle, $theme', (tester) async {
      useScreen(tester);
      const box = Rect.fromLTWH(60, 80, 240, 120);
      await tester.pumpWidget(
        PrintStage(
          tokens: tokens,
          children: [Positioned.fromRect(rect: box, child: const TonerPatch())],
        ),
      );
      final pixels = await stagePixels(tester);
      double ink(Rect area) => pixels.inkOn(tokens.color(.background), area);

      for (final inInk in [isBlue, isMauve]) {
        final print = pixels.boundsOf(box.inflate(40), inInk)!;
        expect(print.width, inInclusiveRange(200, 260));
        expect(print.height, inInclusiveRange(90, 140));
      }

      final plates = [
        tokens.color(.firstInkPlate),
        tokens.color(.secondInkPlate),
      ].map((color) => color.computeLuminance());
      final printed = pixels
          .coloursIn(box)
          .map((color) => color.computeLuminance());
      if (tokens.color(.background).computeLuminance() < 0.5) {
        expect(printed.reduce(max), greaterThan(plates.reduce(max) + 0.03));
      } else {
        expect(printed.reduce(min), lessThan(plates.reduce(min) - 0.03));
      }

      Rect round(double x, double y) =>
          Rect.fromCenter(center: Offset(x, y), width: 30, height: 20);
      final sides = [
        ink(round(box.left + 20, box.center.dy)),
        ink(round(box.right - 20, box.center.dy)),
        ink(round(box.center.dx, box.top + 12)),
        ink(round(box.center.dx, box.bottom - 12)),
      ];
      expect(
        ink(round(box.center.dx, box.center.dy)),
        greaterThan(1.5 * sides.reduce((a, b) => a + b) / 4),
      );
      for (final corner in [
        box.topLeft & const Size(8, 8),
        box.topRight - const Offset(8, 0) & const Size(8, 8),
        box.bottomLeft - const Offset(0, 8) & const Size(8, 8),
        box.bottomRight - const Offset(8, 8) & const Size(8, 8),
      ]) {
        expect(ink(corner), lessThan(0.01), reason: '$corner');
      }
    });
  }
}

void _cornerTests() {
  testWidgets('a corner patch is fullest in its corner and thinnest in the '
      'one across', (tester) async {
    useScreen(tester);
    const box = Rect.fromLTWH(60, 80, 240, 120);
    final half = box.size / 2;
    final quarters = <Alignment, Rect>{
      .topLeft: box.topLeft & half,
      .topRight: box.topCenter & half,
      .bottomLeft: box.centerLeft & half,
      .bottomRight: box.center & half,
    };

    for (final corner in quarters.keys) {
      await tester.pumpWidget(
        PrintStage(
          children: [
            Positioned.fromRect(rect: box, child: TonerPatch.corner(corner)),
          ],
        ),
      );
      final pixels = await stagePixels(tester);
      final ground = osmlThemes['dark']!.color(.background);
      final fullestFirst = quarters.keys.toList()
        ..sort(
          (a, b) => pixels
              .inkOn(ground, quarters[b]!)
              .compareTo(pixels.inkOn(ground, quarters[a]!)),
        );

      expect(fullestFirst.first, corner);
      expect(fullestFirst.last, -corner);
    }
  });

  testWidgets('a corner patch in a box narrower than 100 pixels reaches '
      'further from its corner', (tester) async {
    useScreen(tester);

    /// How far the blue print reaches from its corner, in parts of the box.
    Future<double> reachIn(Size size) async {
      final box = const Offset(60, 80) & size;
      await tester.pumpWidget(
        PrintStage(
          children: [
            Positioned.fromRect(
              rect: box,
              child: const TonerPatch.corner(.topLeft, slide: Size.zero),
            ),
          ],
        ),
      );
      final pixels = await stagePixels(tester);
      return pixels
          .pixelsIn(box.inflate(30))
          .where((pixel) => isBlue(pixel.color))
          .map((pixel) => pixel.at - box.topLeft)
          .map((at) => Offset(at.dx / size.width, at.dy / size.height).distance)
          .reduce(max);
    }

    final narrow = await reachIn(const Size(99, 92));
    final wide = await reachIn(const Size(100, 92));
    expect(narrow, greaterThan(wide + 0.05));
  });
}

void _slideTests() {
  const patches = <String, Widget Function(Size slide, double phase)>{
    'round': _round,
    'corner': _corner,
  };
  for (final MapEntry(key: what, value: patch) in patches.entries) {
    testWidgets('the blue print of a $what patch moves as far as its slide '
        'says, whatever the size of the box', (tester) async {
      useScreen(tester);
      for (final (box, slide) in const [
        (Rect.fromLTWH(60, 80, 240, 120), Size(10, 7)),
        (Rect.fromLTWH(60, 80, 240, 120), Size(4, 2)),
        (Rect.fromLTWH(60, 80, 120, 160), Size(10, 7)),
      ]) {
        Future<Offset> blueAt(double phase) async {
          await tester.pumpWidget(
            PrintStage(
              children: [
                Positioned.fromRect(rect: box, child: patch(slide, phase)),
              ],
            ),
          );
          final pixels = await stagePixels(tester);
          return pixels.boundsOf(box.inflate(40), isBlue)!.center;
        }

        final across = await blueAt(0) - await blueAt(0.5);
        final down = await blueAt(0.25) - await blueAt(0.75);
        final reason = '$slide in $box';
        expect(across.dx, closeTo(2 * slide.width, 1.5), reason: reason);
        expect(across.dy, closeTo(0, 1.5), reason: reason);
        expect(down.dx, closeTo(0, 1.5), reason: reason);
        expect(down.dy, closeTo(2 * slide.height, 1.5), reason: reason);
      }
    });
  }
}

Widget _round(Size slide, double phase) =>
    TonerPatch(slide: slide, phase: phase);

Widget _corner(Size slide, double phase) =>
    TonerPatch.corner(.topLeft, slide: slide, phase: phase);
