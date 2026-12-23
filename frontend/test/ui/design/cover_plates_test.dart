import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/cover_plates.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import 'print_stage.dart';

const _coverColor = Color(0xFF00C000);

/// A plain cover at [cover], on its plates.
Widget _plates(Rect cover, {VoidCallback? onTap}) => Positioned(
  left: cover.left,
  top: cover.top,
  child: CoverPlates(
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
  _pressTests();
}

void _placeTests() {
  // How far a plate may reach past a cover: about an eleventh of its width,
  // and a few pixels for the register and half a character.
  const reaches = [
    (side: 132.0, least: 10.0, most: 24.0),
    (side: 385.0, least: 30.0, most: 48.0),
  ];
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('the mauve plate shows to the lower left of the cover and the '
        'blue one to the lower right, wider the larger it is, $theme', (
      tester,
    ) async {
      useScreen(tester, size: const Size(600, 600));

      for (final (:side, :least, :most) in reaches) {
        final cover = Rect.fromLTWH(90, 80, side, side);
        await tester.pumpWidget(
          PrintStage(tokens: tokens, children: [_plates(cover)]),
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
      }
    });
  }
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
