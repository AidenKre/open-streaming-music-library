import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import 'print_piece.dart';

bool _yellow(int red, int green, int blue) =>
    red > 120 && green > 120 && blue < 60;
bool _blue(int red, int green, int blue) => blue > 120 && red < 60;
bool _paper(int red, int green, int blue) =>
    red == 0x60 && green == 0x60 && blue == 0x60;
bool _any(int red, int green, int blue) => red + green + blue > 0;

const _child = SizedBox(width: 146, height: 44);
const _inside = Rect.fromLTRB(7, 7, 139, 37);

Future<Painting> _paint(WidgetTester tester, Widget box) async {
  await pumpPiece(tester, box, tokens: plainInks);
  return paintingOf(tester);
}

void main() {
  setUpAll(loadAppFonts);

  _frameTests();
  _paperTests();
  _seedTests();
  _updateTests();
  _pressTests();
}

void _frameTests() {
  testWidgets('a frame is typed in its colour on all four edges and takes no '
      'room', (tester) async {
    for (final (OsmlColor color, InkTest ink, InkTest other) in [
      (.borderStrong, _yellow, _blue),
      (.firstInk, _blue, _yellow),
      (.error, _blue, _yellow),
    ]) {
      final painting = await _paint(tester, Box(color: color, child: _child));

      expect(tester.getSize(find.byType(Box)), const Size(146, 44));
      final frame = painting.boundsOf(ink)!;
      expect(frame.left, closeTo(-3, 2), reason: color.name);
      expect(frame.top, closeTo(-3, 2), reason: color.name);
      expect(frame.right, closeTo(149, 2), reason: color.name);
      expect(frame.bottom, closeTo(47, 2), reason: color.name);
      for (final edge in const [
        Rect.fromLTRB(20, -5, 126, 5),
        Rect.fromLTRB(20, 39, 126, 49),
        Rect.fromLTRB(-5, 12, 5, 32),
        Rect.fromLTRB(141, 12, 151, 32),
      ]) {
        final marks = painting.boundsOf(ink, within: edge);
        expect(marks, isNotNull, reason: '${color.name}, $edge');
        expect(
          marks!.longestSide,
          greaterThan(edge.longestSide * 0.6),
          reason: '${color.name}, $edge',
        );
      }
      expect(painting.boundsOf(other), isNull, reason: color.name);
    }
  });
}

void _paperTests() {
  testWidgets('a filled box has paper under its child as far as its frame, an '
      'empty one shows what is behind it', (tester) async {
    final empty = await _paint(tester, const Box(child: _child));
    expect(empty.boundsOf(_any, within: _inside), isNull);

    final filled = await _paint(tester, const Box(filled: true, child: _child));
    expect(filled.boundsOf(_paper, within: _inside), _inside);
    final paper = filled.boundsOf(_paper)!;
    expect(paper.left, closeTo(0, 2));
    expect(paper.top, closeTo(0, 2));
    expect(paper.right, closeTo(146, 2));
    expect(paper.bottom, closeTo(44, 2));
    expect(
      filled.boundsOf(_yellow)!.width,
      closeTo(empty.boundsOf(_yellow)!.width, 2),
    );

    const label = ColoredBox(color: Color(0xFF0000FF), child: _child);
    final labelled = await _paint(
      tester,
      const Box(filled: true, child: label),
    );
    expect(labelled.boundsOf(_blue, within: _inside), _inside);
  });
}

void _seedTests() {
  testWidgets('boxes with one seed are typed alike, with another one '
      'differently', (tester) async {
    Future<Painting> paint(int seed) async {
      await tester.pumpWidget(const SizedBox());
      return _paint(tester, Box(seed: seed, child: _child));
    }

    final first = await paint(3);

    expect((await paint(3)).looksLike(first), isTrue);
    expect((await paint(4)).looksLike(first), isFalse);
  });
}

void _updateTests() {
  testWidgets('a box that changes is painted as a new one is', (tester) async {
    const before = Box(child: _child);
    for (final after in const [
      Box(color: .error, child: _child),
      Box(filled: true, child: _child),
      Box(seed: 1, child: _child),
    ]) {
      await _paint(tester, before);
      final changed = await _paint(tester, after);

      await tester.pumpWidget(const SizedBox());
      final reason = '${after.color}, ${after.filled}, ${after.seed}';
      expect(
        changed.looksLike(await _paint(tester, after)),
        isTrue,
        reason: reason,
      );
    }
  });
}

void _pressTests() {
  testWidgets('a press on an empty part of a box, filled or not, reaches what '
      'is behind it', (tester) async {
    for (final filled in [false, true]) {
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
            Box(filled: filled, child: _child),
          ],
        ),
      );

      await tester.tapAt(tester.getCenter(find.byType(Box)));

      expect(presses, 1, reason: 'filled: $filled');
    }
  });
}
