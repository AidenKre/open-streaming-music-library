import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/typed_frame.dart';

import '../../helpers/app_fonts.dart';
import 'print_piece.dart';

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
  _brokenTests();
  _paperTests();
  _cutTests();
  _marksTests();
  _keptMarksTests();
  _seedTests();
  _updateTests();
  _pressTests();
}

void _frameTests() {
  testWidgets('a frame is typed in its colour on all four edges and takes no '
      'room', (tester) async {
    for (final (OsmlColor color, InkTest ink, InkTest other) in [
      (.borderStrong, yellowInk, blueInk),
      (.firstInk, blueInk, yellowInk),
      (.error, blueInk, yellowInk),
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

void _brokenTests() {
  testWidgets('a broken frame has a mark on each corner and more gaps along '
      'its edges than a plain one', (tester) async {
    int marksOn(Painting painting) => [
      for (var x = 8.0; x < 138; x++)
        if (painting.boundsOf(yellowInk, within: Rect.fromLTWH(x, -5, 1, 10)) !=
            null)
          x,
    ].length;

    final broken = await _paint(
      tester,
      const Box(marks: .broken, child: _child),
    );
    for (final corner in const [
      Offset.zero,
      Offset(146, 0),
      Offset(0, 44),
      Offset(146, 44),
    ]) {
      final at = Rect.fromCenter(center: corner, width: 8, height: 8);
      expect(broken.boundsOf(yellowInk, within: at), isNotNull);
    }
    final plain = await _paint(tester, const Box(child: _child));
    expect(marksOn(broken), lessThan(marksOn(plain) * 0.8));
  });
}

void _paperTests() {
  testWidgets('a filled box has paper under its child as far as its frame, an '
      'empty one shows what is behind it', (tester) async {
    final empty = await _paint(tester, const Box(child: _child));
    expect(empty.boundsOf(_any, within: _inside), isNull);

    final filled = await _paint(tester, const Box(filled: true, child: _child));
    expect(filled.boundsOf(plainPaper, within: _inside), _inside);
    final paper = filled.boundsOf(plainPaper)!;
    expect(paper.left, closeTo(0, 2));
    expect(paper.top, closeTo(0, 2));
    expect(paper.right, closeTo(146, 2));
    expect(paper.bottom, closeTo(44, 2));
    expect(
      filled.boundsOf(yellowInk)!.width,
      closeTo(empty.boundsOf(yellowInk)!.width, 2),
    );

    const label = ColoredBox(color: Color(0xFF0000FF), child: _child);
    final labelled = await _paint(
      tester,
      const Box(filled: true, child: label),
    );
    expect(labelled.boundsOf(blueInk, within: _inside), _inside);
  });
}

void _cutTests() {
  testWidgets('a cut of its own changes the edges of the paper and nothing '
      'else', (tester) async {
    Future<Painting> paint(({int seed, double amplitude})? cut) =>
        _paint(tester, Box(filled: true, seed: 3, cut: cut, child: _child));

    final usual = await paint(null);
    expect((await paint((seed: 3, amplitude: 1.4))).looksLike(usual), isTrue);

    final straight = await paint((seed: 3, amplitude: 0));
    expect(straight.boundsOf(plainPaper), const Rect.fromLTWH(0, 0, 146, 44));
    expect(straight.looksLike(usual), isFalse);
    expect(straight.boundsOf(yellowInk), usual.boundsOf(yellowInk));
    expect((await paint((seed: 14, amplitude: 1.4))).looksLike(usual), isFalse);
  });
}

void _marksTests() {
  testWidgets('each kind of marks types a frame of its own', (tester) async {
    final frames = <Painting>[];
    for (final marks in FrameMarks.values) {
      final frame = await _paint(tester, Box(marks: marks, child: _child));
      expect(frames.any(frame.looksLike), isFalse, reason: marks.name);
      frames.add(frame);
    }
    final usual = await _paint(tester, const Box(child: _child));
    expect(usual.looksLike(frames[FrameMarks.plain.index]), isTrue);
  });
}

void _keptMarksTests() {
  testWidgets('a frame that is painted again lays out no mark again', (
    tester,
  ) async {
    await _paint(tester, const Box(child: _child));
    var laidOut = 0;
    void count(ObjectEvent event) {
      if (event is ObjectCreated && event.object is TextPainter) laidOut++;
    }

    FlutterMemoryAllocations.instance.addListener(count);
    addTearDown(() => FlutterMemoryAllocations.instance.removeListener(count));
    await tester.pumpWidget(const SizedBox());
    final again = await _paint(tester, const Box(child: _child));

    expect(again.boundsOf(yellowInk), isNotNull);
    expect(laidOut, 0);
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
      Box(marks: .closed, child: _child),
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
