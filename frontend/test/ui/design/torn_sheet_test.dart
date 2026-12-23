import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/torn_sheet.dart';

import '../../helpers/app_fonts.dart';
import 'print_piece.dart';

bool _blue(int red, int green, int blue) => blue > 60 && red < 40;
bool _yellow(int red, int green, int blue) =>
    red > 120 && green > 120 && blue < 60;
bool _paper(int red, int green, int blue) =>
    red == green && green == blue && red > 0x30;

const _size = Size(300, 200);
const _sheet = TornSheet(child: SizedBox(width: 300, height: 200));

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
}

void _hatchTests() {
  testWidgets('the hatched print shows along the right and the bottom edge of '
      'a sheet only', (tester) async {
    final painting = await _paint(tester, tokens: plainInks);

    expect(tester.getSize(find.byType(TornSheet)), _size);
    final hatch = painting.boundsOf(_blue)!;
    expect(hatch.right, closeTo(306, 2));
    expect(hatch.bottom, closeTo(206, 2));
    expect(hatch.left, inInclusiveRange(4, 16));
    expect(hatch.top, inInclusiveRange(4, 16));
    expect(
      painting.boundsOf(_blue, within: const Rect.fromLTRB(0, 0, 296, 194)),
      isNull,
    );
    final below = painting.boundsOf(
      _blue,
      within: const Rect.fromLTRB(-10, 204, 310, 210),
    )!;
    expect(below.width, greaterThan(280));
    final beside = painting.boundsOf(
      _blue,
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
    expect(painting.boundsOf(_paper, within: inside), inside);
    final paper = painting.boundsOf(_paper)!;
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
      final marks = painting.boundsOf(_yellow, within: edge);
      expect(marks, isNotNull, reason: '$edge');
      expect(marks!.width, greaterThan(260), reason: '$edge');
    }
    expect(
      painting.boundsOf(_yellow, within: const Rect.fromLTRB(8, 14, 292, 186)),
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
