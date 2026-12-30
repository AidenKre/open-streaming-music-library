import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/torn_sheet.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/image_ledger.dart';
import '../../helpers/painted_pixels.dart';
import 'print_piece.dart';

const _size = Size(300, 200);
const _sheet = TornSheet(child: SizedBox(width: 300, height: 200));
const _fromBottom = TornSheet.fromBottom(
  child: SizedBox(width: 300, height: 200),
);

Future<Painting> _paint(
  WidgetTester tester, {
  required OsmlTokens tokens,
}) async {
  await pumpPiece(tester, _sheet, tokens: tokens);
  return paintingOf(tester);
}

void main() {
  setUpAll(loadAppFonts);

  _hatchTests();
  _paperTests();
  _shadowTests();
  _updateTests();
  _pressTests();
  _doubleLinedTests();
  _doubleLinedInkTests();
  _fromBottomTests();
  _grainTests();
  _failureTests();
}

void _hatchTests() {
  testWidgets('the hatched print shows along the right and the bottom edge of '
      'a sheet only', (tester) async {
    final painting = await _paint(tester, tokens: plainInks);

    expect(tester.getSize(find.byType(TornSheet)), _size);
    final hatch = painting.boundsOf(blueInk)!;
    expect(hatch.right, closeTo(306, 2));
    expect(hatch.bottom, closeTo(206, 2));
    expect(hatch.left, inInclusiveRange(4, 16));
    expect(hatch.top, inInclusiveRange(4, 16));
    expect(
      painting.boundsOf(blueInk, within: const Rect.fromLTRB(0, 0, 296, 194)),
      isNull,
    );
    final below = painting.boundsOf(
      blueInk,
      within: const Rect.fromLTRB(-10, 204, 310, 210),
    )!;
    expect(below.width, greaterThan(280));
    final beside = painting.boundsOf(
      blueInk,
      within: const Rect.fromLTRB(302, -10, 310, 210),
    )!;
    expect(beside.height, greaterThan(180));
  });
}

void _paperTests() {
  testWidgets('the paper covers its place, torn further at the top and the '
      'bottom than it is cut at the sides', (tester) async {
    final painting = await _paint(tester, tokens: plainInks);

    const inside = Rect.fromLTRB(8, 12, 292, 188);
    expect(painting.boundsOf(plainPaper, within: inside), inside);
    final paper = painting.boundsOf(plainPaper)!;
    expect(paper.top, inInclusiveRange(-4, -2));
    expect(paper.bottom, inInclusiveRange(202, 204));
    expect(paper.left, inInclusiveRange(-1, 1));
    expect(paper.right, inInclusiveRange(299, 301));
  });

  testWidgets('marks are typed along the torn top and bottom edges of a sheet '
      'only', (tester) async {
    final painting = await _paint(tester, tokens: plainInks);

    for (final edge in const [
      Rect.fromLTRB(-5, -8, 305, 9),
      Rect.fromLTRB(-5, 190, 305, 207),
    ]) {
      final marks = painting.boundsOf(yellowInk, within: edge);
      expect(marks, isNotNull, reason: '$edge');
      expect(marks!.width, greaterThan(260), reason: '$edge');
    }
    expect(
      painting.boundsOf(
        yellowInk,
        within: Rect.fromLTRB(8, TornSheet.edgeRoom.height!, 292, 186),
      ),
      isNull,
    );
  });
}

void _shadowTests() {
  testWidgets('a sheet casts a soft shadow, a third as strong on the '
      'light theme', (tester) async {
    /// The part of the light on [ground] that is lost 12 pixels below a sheet.
    Future<double> shadeOn(OsmlTokens tokens, Color ground) async {
      final painting = await _paint(
        tester,
        tokens: OsmlTokens(
          color: (token) => token == .background ? ground : tokens.color(token),
        ),
      );
      return 1 - painting.colorAt(const Offset(150, 212)).r / ground.r;
    }

    // The dark theme's own ground is too near black to measure a shade on.
    expect(
      await shadeOn(OsmlTokens.dark, const Color(0xFF505050)),
      closeTo(0.47, 0.05),
    );
    expect(
      await shadeOn(OsmlTokens.light, const Color(0xFFFFFFFF)),
      closeTo(0.14, 0.03),
    );
  });
}

void _updateTests() {
  testWidgets('a sheet whose colours change is painted as a new one is', (
    tester,
  ) async {
    for (final OsmlColor token in [
      .panelAlt,
      .borderStrong,
      .firstInk,
      .shadow,
    ]) {
      final after = OsmlTokens(
        color: (t) => t == token ? const Color(0xFFFFFFFF) : plainInks.color(t),
      );
      final before = await _paint(tester, tokens: plainInks);
      final changed = await _paint(tester, tokens: after);

      await tester.pumpWidget(const SizedBox());
      final fresh = await _paint(tester, tokens: after);
      expect(changed.looksLike(fresh), isTrue, reason: token.name);
      expect(changed.looksLike(before), isFalse, reason: token.name);
    }
  });
}

void _pressTests() {
  testWidgets('a press on an empty part of a sheet does not reach what is '
      'behind it', (tester) async {
    var presses = 0;
    await pumpPiece(
      tester,
      Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => presses++,
            ),
          ),
          _sheet,
        ],
      ),
    );

    await tester.tapAt(tester.getCenter(find.byType(TornSheet)));

    expect(presses, 0);
  });
}

const _lined = TornSheet.doubleLined(child: SizedBox(width: 300, height: 200));

Future<Painting> _paintLined(
  WidgetTester tester, {
  required OsmlTokens tokens,
}) async {
  await pumpPiece(tester, _lined, tokens: tokens);
  return paintingOf(tester);
}

/// How many of the 140 rows of pixels from 30 to 170 below the top of a piece
/// have some of [ink] between [left] and [right].
int _rowsWith(
  InkTest ink,
  PaintedPixels pixels, {
  required double left,
  required double right,
}) => {
  for (final (:at, color: Color(:r, :g, :b)) in pixels.pixelsIn(
    Rect.fromLTRB(left, 30, right, 170).translate(pieceMargin, pieceMargin),
  ))
    if (ink((r * 255).round(), (g * 255).round(), (b * 255).round())) at.dy,
}.length;

void _doubleLinedTests() {
  testWidgets('a double lined sheet has a frame in the strong ink 8 pixels '
      'inside its edge and one in the weak ink 12 pixels inside', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);
    final painting = await _paintLined(tester, tokens: plainInks);

    expect(tester.getSize(find.byType(TornSheet)), _size);
    // The marks on the corners of the frame reach 3 pixels out of it, and stand
    // a pixel low.
    expect(
      painting.boundsOf(cyanInk),
      rectMoreOrLessEquals(const Rect.fromLTRB(9, 10, 291, 192), epsilon: 1.5),
    );
    // Clear of the marks along the torn edges.
    final strong = painting.boundsOf(
      yellowInk,
      within: const Rect.fromLTRB(-5, 20, 305, 180),
    )!;
    expect(strong.left, closeTo(8, 2));
    expect(strong.right, closeTo(292, 2));
    expect(strong.height, greaterThan(150));
    expect(
      painting.boundsOf(
        (red, green, blue) =>
            yellowInk(red, green, blue) || cyanInk(red, green, blue),
        within: const Rect.fromLTRB(17, 17, 283, 183),
      ),
      isNull,
      reason: 'inside the frames',
    );
    for (final level in const [
      Rect.fromLTRB(20, 7, 280, 12),
      Rect.fromLTRB(20, 190, 280, 194),
    ]) {
      expect(
        painting.boundsOf(yellowInk, within: level)!.width,
        greaterThan(230),
        reason: '$level',
      );
    }

    // '|' closes the outer upright, ':' leaves gaps in the inner one.
    final pixels = await PaintedPixels.of(
      tester,
      find.byType(RepaintBoundary).first,
    );
    expect(_rowsWith(yellowInk, pixels, left: 6, right: 11), 140);
    expect(_rowsWith(cyanInk, pixels, left: 10, right: 15), lessThan(100));
  });

  testWidgets('behind a double lined sheet the print in the second ink shows '
      'further out than the one in the first ink, and lies under it', (
    tester,
  ) async {
    final painting = await _paintLined(tester, tokens: plainInks);

    final first = painting.boundsOf(blueInk)!;
    expect(first.right, closeTo(310, 1.5));
    expect(first.bottom, closeTo(210, 1.5));
    expect(first.left, inInclusiveRange(7, 19));
    expect(first.top, inInclusiveRange(7, 19));
    final second = painting.boundsOf(redInk)!;
    expect(second.right, closeTo(316, 1.5));
    expect(second.bottom, closeTo(216, 1.5));
    expect(second.left, inInclusiveRange(12, 26));
    expect(second.top, inInclusiveRange(12, 26));

    for (final ink in [blueInk, redInk]) {
      expect(
        painting.boundsOf(ink, within: const Rect.fromLTRB(0, 0, 296, 194)),
        isNull,
        reason: 'on the paper',
      );
    }
  });

  testWidgets('beside a double lined sheet the first ink lies over the second '
      'where their prints cross', (tester) async {
    await pumpPiece(tester, _lined, tokens: plainInks);
    final pixels = await PaintedPixels.of(
      tester,
      find.byType(RepaintBoundary).first,
    );

    final beside = const Rect.fromLTRB(
      302,
      20,
      308,
      190,
    ).translate(pieceMargin, pieceMargin);
    final crossings = [
      for (final (at: _, :color) in pixels.pixelsIn(beside))
        if (color.r > 0.2 && color.b > 0.2 && color.g < 0.1) color,
    ];
    expect(crossings, isNotEmpty);
    final blue = crossings.where((color) => color.b > color.r).length;
    expect(blue / crossings.length, greaterThan(0.6));
  });
}

void _doubleLinedInkTests() {
  testWidgets('a double lined sheet whose colours change is painted as a new '
      'one is', (tester) async {
    for (final OsmlColor token in [
      .panelAlt,
      .borderStrong,
      .border,
      .firstInk,
      .secondInk,
      .shadow,
    ]) {
      final after = OsmlTokens(
        color: (t) => t == token ? const Color(0xFFFFFFFF) : plainInks.color(t),
      );
      final before = await _paintLined(tester, tokens: plainInks);
      final changed = await _paintLined(tester, tokens: after);

      await tester.pumpWidget(const SizedBox());
      final fresh = await _paintLined(tester, tokens: after);
      expect(changed.looksLike(fresh), isTrue, reason: token.name);
      expect(changed.looksLike(before), isFalse, reason: token.name);
    }
  });
}

void _fromBottomTests() {
  testWidgets(
    'the print behind a sheet from the bottom shows 5 pixels past its '
    'right and its top edge only',
    (tester) async {
      await pumpPiece(tester, _fromBottom, tokens: plainInks);
      final painting = await paintingOf(tester);

      expect(tester.getSize(find.byType(TornSheet)), _size);
      final hatch = painting.boundsOf(blueInk)!;
      expect(hatch.right, closeTo(304, 2));
      expect(hatch.top, closeTo(-4, 2));
      expect(hatch.bottom, lessThanOrEqualTo(201));
      expect(hatch.left, inInclusiveRange(2, 16));
      expect(
        painting.boundsOf(blueInk, within: const Rect.fromLTRB(0, 6, 297, 200)),
        isNull,
      );
    },
  );

  testWidgets('a sheet from the bottom is torn and marked along its top only, '
      'and casts no soft shadow', (tester) async {
    await pumpPiece(tester, _fromBottom, tokens: plainInks);
    final painting = await paintingOf(tester);

    final paper = painting.boundsOf(plainPaper)!;
    expect(paper.top, inInclusiveRange(-4, -2));
    expect(paper.bottom, inInclusiveRange(199, 201));
    const top = Rect.fromLTRB(-5, -8, 305, 9);
    expect(painting.boundsOf(yellowInk, within: top)!.width, greaterThan(260));
    expect(
      painting.boundsOf(
        yellowInk,
        within: Rect.fromLTRB(-5, TornSheet.edgeRoom.height!, 305, 210),
      ),
      isNull,
    );

    const ground = Color(0xFF505050);
    await pumpPiece(
      tester,
      _fromBottom,
      tokens: OsmlTokens(
        color: (token) =>
            token == .background ? ground : OsmlTokens.dark.color(token),
      ),
    );
    final onGrey = await paintingOf(tester);
    for (final beside in const [Offset(150, 212), Offset(-12, 150)]) {
      expect(onGrey.colorAt(beside), ground, reason: '$beside');
    }
  });
}

/// Whether the pixel is paper of [plainInks] with some of the text colour on
/// it.
bool _grain(int red, int green, int blue) => green > red + 6 && red == blue;

void _grainTests() {
  testWidgets('the whole paper of a sheet from the bottom has a faint print in '
      'the colour of the text, that of a centred sheet has none', (
    tester,
  ) async {
    const paper = Rect.fromLTRB(6, 9, 294, 197);
    await pumpPiece(tester, _fromBottom, tokens: plainInks);
    final fromBottom = await paintingOf(tester);

    final grain = fromBottom.boundsOf(_grain, within: paper)!;
    expect(grain.width, greaterThan(270));
    expect(grain.height, greaterThan(170));
    expect(
      fromBottom.boundsOf(
        (red, green, blue) => green > red + 110,
        within: paper,
      ),
      isNull,
      reason: 'a strong mark',
    );

    final centred = await _paint(tester, tokens: plainInks);
    expect(centred.boundsOf(_grain, within: paper), isNull);
  });

  testWidgets('the print on a sheet from the bottom is made once, also when '
      'the sheet is painted again, and anew for another theme', (tester) async {
    final images = ImageLedger();
    await pumpPiece(tester, _fromBottom);
    expect(images.made, 1);

    tester.renderObject(find.byType(TornSheet)).markNeedsPaint();
    await tester.pump();
    expect(images.made, 1);

    await pumpPiece(tester, _fromBottom, tokens: OsmlTokens.light);
    expect(images.made, 2);
    expect(images.live, hasLength(1));
    final changed = await paintingOf(tester);

    await tester.pumpWidget(const SizedBox());
    expect(images.live, isEmpty);
    await pumpPiece(tester, _fromBottom, tokens: OsmlTokens.light);
    expect(changed.looksLike(await paintingOf(tester)), isTrue);
  });
}

void _failureTests() {
  const sheet = TornSheet.failure(child: SizedBox(width: 300, height: 200));

  testWidgets('the print behind the sheet of a failure is in the error ink and '
      'shows 7 pixels past its right and its bottom edge only', (tester) async {
    // The error has the first ink's own blue there.
    final inks = OsmlTokens(
      color: (token) =>
          token == .error ? const Color(0xFFFF0000) : plainInks.color(token),
    );
    await pumpPiece(tester, sheet, tokens: inks);
    final painting = await paintingOf(tester);

    expect(tester.getSize(find.byType(TornSheet)), _size);
    expect(painting.boundsOf(blueInk), isNull);
    final hatch = painting.boundsOf(redInk)!;
    expect(hatch.right, closeTo(306, 2));
    expect(hatch.bottom, closeTo(206, 2));
    expect(hatch.left, inInclusiveRange(4, 16));
    expect(hatch.top, inInclusiveRange(4, 16));
    expect(
      painting.boundsOf(redInk, within: const Rect.fromLTRB(0, 0, 296, 194)),
      isNull,
    );
  });

  testWidgets('the sheet of a failure is torn and marked along its bottom '
      'only, and casts no soft shadow', (tester) async {
    await pumpPiece(tester, sheet, tokens: plainInks);
    final painting = await paintingOf(tester);

    final paper = painting.boundsOf(plainPaper)!;
    expect(paper.top, inInclusiveRange(-1, 1));
    expect(paper.bottom, inInclusiveRange(202, 204));
    const bottom = Rect.fromLTRB(-5, 190, 305, 207);
    expect(
      painting.boundsOf(yellowInk, within: bottom)!.width,
      greaterThan(260),
    );
    expect(
      painting.boundsOf(
        yellowInk,
        within: const Rect.fromLTRB(-5, -8, 305, 186),
      ),
      isNull,
    );

    const ground = Color(0xFF505050);
    await pumpPiece(
      tester,
      sheet,
      tokens: OsmlTokens(
        color: (token) =>
            token == .background ? ground : OsmlTokens.dark.color(token),
      ),
    );
    final onGrey = await paintingOf(tester);
    expect(onGrey.colorAt(const Offset(150, 212)), ground);
  });
}
