import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/rain_drips.dart';

import '../../helpers/app_fonts.dart';
import 'print_piece.dart';
import 'rain_stage.dart';

const _bar = Size(300, 60);

/// How long it takes until both ends have dripped as they did before.
const _round = Duration(seconds: 20);

/// The two ends of [_bar] that a drip may wet.
const _leftEnd = Rect.fromLTWH(0, 0, 36, 60);
const _rightEnd = Rect.fromLTWH(264, 0, 36, 60);

void main() {
  setUpAll(loadAppFonts);

  _dripTests();
  _barTests();
  _stopTests();
}

RainDrips _drips({
  bool isFalling = true,
  Color firstInk = const Color(0xFF0000FF),
  Color secondInk = const Color(0xFFFF0000),
}) => RainDrips(
  isFalling: isFalling,
  firstInk: firstInk,
  secondInk: secondInk,
  background: const Color(0xFF000000),
);

RainStage _stage(WidgetTester tester, {Size bar = _bar}) {
  // Just the sheet with the bar, as the test looks at many pictures of it.
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = Size(
      bar.width + 2 * pieceMargin,
      bar.height + 2 * pieceMargin,
    );
  addTearDown(tester.view.reset);
  return RainStage(tester, size: bar, rain: _drips);
}

void _dripTests() {
  testWidgets('water drips at both ends of the bar and nowhere else, and no '
      'frame is drawn between two drips', (tester) async {
    final stage = _stage(tester);
    await stage.show();
    var painting = await paintingOf(tester);
    final wetEnds = <Rect>{};
    var stepsWithoutFrame = 0;

    for (var past = Duration.zero; past < _round; past += rainStep) {
      final wasWet = painting.boundsOf(isInked) != null;
      final frames = await stage.framesIn(rainStep);
      if (frames == 0) {
        stepsWithoutFrame++;
        continue;
      }
      painting = await paintingOf(tester);
      expect(
        wasWet || painting.boundsOf(isInked) != null,
        isTrue,
        reason: 'a frame without a drip after $past',
      );
      wetEnds.addAll([
        for (final end in const [_leftEnd, _rightEnd])
          if (painting.boundsOf(isInked, within: end) != null) end,
      ]);
      final between = Rect.fromLTRB(_leftEnd.right, 0, _rightEnd.left, 60);
      expect(painting.boundsOf(isInked, within: between), isNull);
    }

    expect(wetEnds, {_leftEnd, _rightEnd});
    expect(stepsWithoutFrame, greaterThan(30));
  });

  testWidgets('a drip runs down to the foot of a high bar at both ends', (
    tester,
  ) async {
    const high = Size(300, 227);
    final stage = _stage(tester, bar: high);
    await stage.show();
    final wetFeet = <Rect>{};

    for (var past = Duration.zero; past < _round; past += rainStep) {
      if (await stage.framesIn(rainStep) == 0) continue;
      final painting = await paintingOf(tester);
      wetFeet.addAll([
        for (final end in const [_leftEnd, _rightEnd])
          if (Rect.fromLTRB(end.left, high.height - 20, end.right, high.height)
              case final foot
              when painting.boundsOf(isInked, within: foot) != null)
            foot,
      ]);
    }

    expect(wetFeet, hasLength(2));
  });

  testWidgets('new inks show at once on a drip that runs', (tester) async {
    const green = Color(0xFF00FF00);
    bool isOldInk(int red, int green, int blue) => red + blue > 0;
    final stage = _stage(tester);
    await stage.show();
    var steps = 0;
    while ((await paintingOf(tester)).boundsOf(isOldInk) == null) {
      expect(steps++, lessThan(100), reason: 'nothing drips');
      await tester.pump(rainStep);
    }

    stage.rain = ({required isFalling}) =>
        _drips(isFalling: isFalling, firstInk: green, secondInk: green);
    await stage.show();

    final painting = await paintingOf(tester);
    expect(painting.boundsOf(isOldInk), isNull);
    expect(painting.boundsOf(isInked), isNotNull);
  });
}

void _barTests() {
  testWidgets('a press on either end of the bar reaches the bar, which is not '
      'drawn again for a drip', (tester) async {
    final pressed = <double>[];
    final bar = PaintCounter();
    final stage = _stage(tester)
      ..rain = ({required isFalling}) => Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) => pressed.add(details.localPosition.dx),
            child: CustomPaint(painter: bar),
          ),
          _drips(isFalling: isFalling),
        ],
      );
    await stage.show();
    final paints = bar.paints;
    final place = tester.getRect(find.byType(RainDrips));

    for (var second = 0; second < _round.inSeconds; second++) {
      await tester.tapAt(place.centerLeft + const Offset(14, 0));
      await tester.tapAt(place.centerRight - const Offset(14, 0));
      await stage.framesIn(const Duration(seconds: 1));
    }

    expect(pressed, [
      for (var second = 0; second < _round.inSeconds; second++) ...[14, 286],
    ]);
    expect(bar.paints, paints);
    final painters = tester.renderObjectList<RenderCustomPaint>(
      find.descendant(
        of: find.byType(RainDrips),
        matching: find.byType(CustomPaint),
      ),
    );
    expect(
      painters.map((painter) => painter.size.width),
      everyElement(lessThanOrEqualTo(_leftEnd.width)),
    );
  });
}

void _stopTests() {
  for (final MapEntry(key: where, value: way) in rainStops.entries) {
    testWidgets('a bar with rain $where draws no frame for a drip, and then '
        'drips again', (tester) async {
      final stage = _stage(tester);
      await stage.show();
      expect(await stage.framesIn(_round), greaterThan(0));

      await way.stop(stage);
      // The frame that was asked for before the stop, if there is one.
      await tester.pump();
      expect(await stage.framesIn(_round), 0);
      await way.goOn(stage);

      expect(await stage.framesIn(_round), greaterThan(0));
    });
  }
}
