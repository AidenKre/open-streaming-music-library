import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/rain_layer.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/new_images.dart';
import 'print_piece.dart';
import 'rain_stage.dart';

const _red = Color(0xFFFF0000);
const _green = Color(0xFF00FF00);
const _blue = Color(0xFF0000FF);
const _black = Color(0xFF000000);
const _white = Color(0xFFFFFFFF);

void main() {
  setUpAll(loadAppFonts);

  _placeTests();
  _stopTests();
  _frameTests();
  _changeTests();
}

RainLayer _layer({
  bool isFalling = true,
  Color firstInk = _blue,
  Color secondInk = _red,
  Color background = _black,
  double? edge = 300,
}) => RainLayer(
  isFalling: isFalling,
  firstInk: firstInk,
  secondInk: secondInk,
  background: background,
  edge: edge,
);

RainStage _stage(
  WidgetTester tester, {
  RainLayer? layer,
  Size size = const Size(300, 400),
}) => RainStage(
  tester,
  size: size,
  rain: ({required isFalling}) => layer ?? _layer(isFalling: isFalling),
);

void _placeTests() {
  testWidgets('after 1.3 seconds a drop is drawn at its place, leaning, with '
      'its first ink on top', (tester) async {
    final stage = _stage(tester, layer: _layer(edge: null));
    await stage.show();
    await tester.pump(const Duration(milliseconds: 1300));

    final painting = await paintingOf(tester);

    // The drop stands alone here, its head at (269, 88) and its last character
    // at (281, 56).
    const around = Rect.fromLTRB(253, 46, 299, 100);
    final head = painting.boundsOf(
      isInked,
      within: Rect.fromLTRB(around.left, 81, around.right, around.bottom),
    )!;
    final tail = painting.boundsOf(
      isInked,
      within: Rect.fromLTRB(around.left, around.top, around.right, 62),
    )!;
    expect(head.center.dx, closeTo(270.5, 4));
    expect(tail.center.dx, closeTo(282, 4));
    // A fifth of an ink is 51 of 255. The second print is paler.
    expect(
      painting.boundsOf((red, _, blue) => blue > 38, within: around),
      isNotNull,
    );
    expect(
      painting.boundsOf((red, _, blue) => red > 38, within: around),
      isNull,
    );
  });
}

void _stopTests() {
  for (final MapEntry(key: where, value: way) in rainStops.entries) {
    testWidgets('rain $where draws no frame, and then goes on where it '
        'stopped', (tester) async {
      await _stage(tester).show();
      await tester.pump(const Duration(seconds: 1));
      final last = await paintingOf(tester);
      await tester.pump(rainStep);
      final next = await paintingOf(tester);
      expect(next.looksLike(last), isFalse);

      final stage = _stage(tester);
      await stage.show();
      await tester.pump(const Duration(seconds: 1));
      await way.stop(stage);
      // The frame that was asked for before the stop, if there is one.
      await tester.pump();
      expect(await stage.framesIn(const Duration(seconds: 3)), 0);
      await way.goOn(stage);
      await tester.pump(rainStep);

      expect((await paintingOf(tester)).looksLike(next), isTrue);
    });
  }
}

void _frameTests() {
  testWidgets('the rain draws ten frames a second, none of them with the page '
      'in front of it, and makes no picture for one', (tester) async {
    final page = PaintCounter();
    final stage = RainStage(
      tester,
      size: const Size(300, 400),
      rain: ({required isFalling}) => Stack(
        fit: StackFit.expand,
        children: [
          _layer(isFalling: isFalling),
          CustomPaint(painter: page),
        ],
      ),
    );
    await stage.show();
    await tester.pump(const Duration(seconds: 1));
    final paints = page.paints;
    final imagesMade = countNewImages();

    final frames = await stage.framesIn(
      const Duration(seconds: 1),
      step: const Duration(milliseconds: 10),
    );

    expect(frames, inInclusiveRange(9, 11));
    expect(page.paints, paints);
    expect(imagesMade(), 0);
  });
}

void _changeTests() {
  for (final (change, layer) in [
    ('another first ink', _layer(firstInk: _green)),
    ('another second ink', _layer(secondInk: _green)),
    ('another background', _layer(background: _white)),
    ('a higher edge', _layer(edge: 180)),
    ('no edge any more', _layer(edge: null)),
  ]) {
    testWidgets('$change shows at once, as if it had been so from the start', (
      tester,
    ) async {
      const time = Duration(milliseconds: 1300);
      await _stage(tester, layer: layer).show();
      await tester.pump(time);
      final wanted = await paintingOf(tester);

      final stage = _stage(tester);
      await stage.show();
      await tester.pump(time);
      expect((await paintingOf(tester)).looksLike(wanted), isFalse);
      stage.rain = ({required isFalling}) => layer;
      await stage.show();

      expect((await paintingOf(tester)).looksLike(wanted), isTrue);
    });
  }

  testWidgets('a layer that is laid out larger, and not built again, rains '
      'over all of its new area', (tester) async {
    const time = Duration(milliseconds: 1300);
    const larger = Size(400, 500);
    final layer = _layer(edge: null);
    await _stage(tester, layer: layer, size: larger).show();
    await tester.pump(time);
    final wanted = await paintingOf(tester);

    final stage = _stage(tester, layer: layer);
    await stage.show();
    await tester.pump(time);
    stage.size = larger;
    await stage.show();

    expect((await paintingOf(tester)).looksLike(wanted), isTrue);
  });

  testWidgets('rain that is switched off leaves nothing on the page', (
    tester,
  ) async {
    final stage = _stage(tester);
    await stage.show();
    await tester.pump(const Duration(seconds: 1));
    expect((await paintingOf(tester)).boundsOf(isInked), isNotNull);

    await stage.show(isFalling: false);

    expect((await paintingOf(tester)).boundsOf(isInked), isNull);
  });
}
