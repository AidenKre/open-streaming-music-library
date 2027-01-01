import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/cover_plates.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/painted_pixels.dart';
import 'print_stage.dart';

const _coverColor = Color(0xFF00C000);

/// A plain cover at [cover], on its plates.
Widget _plates(
  Rect cover, {
  double reach = 1,
  double? phase,
  VoidCallback? onTap,
}) => Positioned(
  left: cover.left,
  top: cover.top,
  child: CoverPlates(
    reach: reach,
    phase: phase,
    child: GestureDetector(
      onTap: onTap,
      child: ColoredBox(
        color: _coverColor,
        child: SizedBox.fromSize(size: cover.size),
      ),
    ),
  ),
);

void main() {
  setUpAll(loadAppFonts);

  _placeTests();
  _reachTests();
  _phaseTests();
  _pressTests();
}

/// Expects ink directly at [cover] wherever a plate comes out from under it.
void _expectNoBareStrip(
  PaintedPixels pixels,
  Rect cover, {
  required String reason,
}) {
  final Rect(:left, :top, :right, :bottom, center: Offset(:dx, :dy)) = cover;
  for (final (side, strip, isInk) in [
    ('left', Rect.fromLTRB(left - 10, dy, left, bottom), isMauve),
    ('right', Rect.fromLTRB(right, top, right + 10, dy), isBlue),
    ('lower left', Rect.fromLTRB(left, bottom, dx, bottom + 10), isMauve),
    ('lower right', Rect.fromLTRB(dx, bottom, right, bottom + 10), isBlue),
  ]) {
    expect(
      pixels.boundsOf(strip, isInk),
      isNotNull,
      reason: '$side of $reason',
    );
  }
}

void _placeTests() {
  // Between the least and the most that a plate may reach past the cover: its
  // reach, and a few pixels for the register and half a character.
  const covers = [
    (side: 132.0, reach: 0.4, least: 10.0, most: 24.0),
    (side: 385.0, reach: 1.1, least: 30.0, most: 48.0),
  ];
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('the mauve plate shows to the lower left of the cover and the '
        'blue one to the lower right, and neither above nor on it, $theme', (
      tester,
    ) async {
      useScreen(tester, size: const Size(600, 600));

      for (final (:side, :reach, :least, :most) in covers) {
        final cover = Rect.fromLTWH(90, 80, side, side);
        await tester.pumpWidget(
          PrintStage(
            tokens: tokens,
            children: [_plates(cover, reach: reach)],
          ),
        );
        final pixels = await stagePixels(tester);
        final room = cover.inflate(80);
        final left = Rect.fromLTRB(room.left, room.top, 90, room.bottom);
        final right = Rect.fromLTRB(
          cover.right,
          room.top,
          room.right,
          room.bottom,
        );
        final above = Rect.fromLTRB(room.left, room.top, room.right, 80);
        final below = Rect.fromLTRB(
          room.left,
          cover.bottom,
          room.right,
          room.bottom,
        );
        final reason = 'a cover of $side';

        final mauve = pixels.boundsOf(left, isMauve)!;
        expect(
          cover.left - mauve.left,
          inInclusiveRange(least, most),
          reason: reason,
        );
        expect(pixels.boundsOf(left, isBlue), isNull, reason: reason);

        final blue = pixels.boundsOf(right, isBlue)!;
        expect(
          blue.right - cover.right,
          inInclusiveRange(least, most),
          reason: reason,
        );
        expect(pixels.boundsOf(right, isMauve), isNull, reason: reason);

        expect(pixels.boundsOf(above, isBlue), isNull, reason: reason);
        expect(pixels.boundsOf(above, isMauve), isNull, reason: reason);
        expect(pixels.boundsOf(below, isBlue), isNotNull, reason: reason);
        expect(pixels.boundsOf(below, isMauve), isNotNull, reason: reason);

        expect(
          pixels.coloursIn(cover.deflate(1)),
          {_coverColor},
          reason: 'nothing is printed on $reason',
        );
        _expectNoBareStrip(pixels, cover, reason: reason);
      }
    });
  }
}

void _reachTests() {
  testWidgets('a given reach says how far each plate stands out from the cover '
      'and leaves no bare strip between them', (tester) async {
    useScreen(tester, size: const Size(600, 600));
    const cover = Rect.fromLTWH(90, 80, 236, 236);
    final room = cover.inflate(80);

    Future<({double left, double right, double mauveFoot, double blueFoot})>
    endsAt(double reach) async {
      await tester.pumpWidget(
        PrintStage(children: [_plates(cover, reach: reach)]),
      );
      final pixels = await stagePixels(tester);
      _expectNoBareStrip(pixels, cover, reason: 'a cover at reach $reach');
      final leftHalf = Rect.fromLTRB(
        room.left,
        cover.bottom,
        cover.left + 40,
        room.bottom,
      );
      final rightHalf = Rect.fromLTRB(
        cover.right - 40,
        cover.bottom,
        room.right,
        room.bottom,
      );
      return (
        left: pixels.boundsOf(room, isMauve)!.left,
        right: pixels.boundsOf(room, isBlue)!.right,
        mauveFoot: pixels.boundsOf(leftHalf, isMauve)!.bottom,
        blueFoot: pixels.boundsOf(rightHalf, isBlue)!.bottom,
      );
    }

    final near = await endsAt(0.4);
    final far = await endsAt(1.1);

    expect(near.left - far.left, closeTo(0.7 * 26, 1));
    expect(far.mauveFoot - near.mauveFoot, closeTo(0.7 * 30, 1));
    expect(far.right - near.right, closeTo(0.7 * 30, 1));
    expect(far.blueFoot - near.blueFoot, closeTo(0.7 * 22, 1));
  });
}

void _phaseTests() {
  const cover = Rect.fromLTWH(90, 80, 380, 380);

  /// The ink from [near] to [far] pixels right of the cover, over its upper
  /// half.
  Future<double> inkAt(
    WidgetTester tester,
    double phase, {
    required double near,
    required double far,
  }) async {
    await tester.pumpWidget(
      PrintStage(children: [_plates(cover, reach: 1.1, phase: phase)]),
    );
    final pixels = await stagePixels(tester);
    return pixels.inkOn(
      OsmlTokens.dark.color(.background),
      Rect.fromLTRB(
        cover.right + near,
        cover.top,
        cover.right + far,
        cover.center.dy,
      ),
    );
  }

  testWidgets('the bands of a plate run outward from the cover', (
    tester,
  ) async {
    useScreen(tester, size: const Size(600, 600));
    Future<double> outerToInner(double phase) async =>
        await inkAt(tester, phase, near: 14, far: 24) /
        await inkAt(tester, phase, near: 0, far: 10);

    // A crest is about 18 pixels out at 0.05, and a trough at 0.15.
    final crest = await outerToInner(0.05);
    final trough = await outerToInner(0.15);
    expect(crest, greaterThan(trough));
  });

  testWidgets('plates are heavier on a beat than between two', (tester) async {
    useScreen(tester, size: const Size(600, 600));

    // Over the four beats of a band, its crests and troughs even out.
    Future<double> inkOverABand({required double fromBeat}) async {
      var sum = 0.0;
      for (var beat = 0; beat < 4; beat++) {
        sum += await inkAt(tester, (beat + fromBeat) / 20, near: 0, far: 24);
      }
      return sum / 4;
    }

    final on = await inkOverABand(fromBeat: 0);
    final between = await inkOverABand(fromBeat: 0.5);
    expect(on, greaterThan(1.05 * between));
  });
}

void _pressTests() {
  testWidgets('plates leave the cover its place and its presses and take none '
      'themselves', (tester) async {
    useScreen(tester);
    final pressed = <String>[];
    const cover = Rect.fromLTWH(60, 80, 220, 220);
    await tester.pumpWidget(
      PrintStage(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: .opaque,
              onTap: () => pressed.add('behind'),
            ),
          ),
          _plates(cover, onTap: () => pressed.add('cover')),
        ],
      ),
    );
    expect(tester.getRect(find.byType(CoverPlates)), cover);

    await tester.tapAt(cover.center);
    await tester.tapAt(cover.centerRight + const Offset(6, 0));
    await tester.tapAt(cover.bottomCenter + const Offset(0, 6));
    expect(pressed, ['cover', 'behind', 'behind']);
  });
}
