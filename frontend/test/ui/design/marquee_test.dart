import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/marquee.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/painted_pixels.dart';
import 'motion_stage.dart';

/// Draws every letter as a full square, 14.24 px wide in the body step, also
/// when the app's fonts are loaded. The height of a line is a whole number of
/// pixels.
const _square = TextStyle(fontFamily: 'FlutterTest');

/// 227.84 px wide, one square at each end and nothing between them. Its start
/// comes round after 283.84 px, in 16.402 s.
const _long = 'A              B';

/// 142.4 px wide. Its start comes round after 198.4 px, in 12.518 s.
const _shorter = 'C        D';

const _bodyHeight = 19.0;

/// The room beside a box 120 px wide in which a column of ':' stands.
const _leftOfBox = Rect.fromLTRB(-9, 0, -0.5, _bodyHeight);
const _rightOfBox = Rect.fromLTRB(120.5, 0, 129, _bodyHeight);

final Color _textColour = OsmlTokens.dark.color(.text);

void main() {
  setUpAll(loadAppFonts);

  _lookTests();
  _sizeTests();
  _positionTests();
  _rightToLeftTests();
  _columnTests();
  _printTests();
  _cutTests();
  _twoLineTests();
  _rebuildTests();
  _readingTests();
}

Marquee _marquee(List<String> texts) => Marquee(
  lines: [for (final text in texts) MarqueeLine(text, style: _square)],
);

/// Shows [texts] on a stage of their own and lets [time] run.
Future<PaintedPixels> _after(
  WidgetTester tester,
  Duration time,
  List<String> texts,
) async {
  useStageScreen(tester);
  await tester.pumpWidget(
    MotionStage(key: UniqueKey(), child: _marquee(texts)),
  );
  await runFor(tester, time);
  return stagePixels(tester);
}

/// Shows [line] in at most [room].
Future<void> _pumpIn(WidgetTester tester, double room, MarqueeLine line) =>
    tester.pumpWidget(
      MotionStage(
        room: BoxConstraints(maxWidth: room),
        child: Marquee(lines: [line]),
      ),
    );

/// Where the letter in [area] of the part begins, from the left side of the
/// box; null when none is there.
double? _letterIn(PaintedPixels pixels, Rect area) {
  final bounds = pixels.boundsOf(onStage(area), isInk);
  return bounds == null ? null : bounds.left - stageCorner.dx;
}

/// The part of the box from [left] to [right], in the line that starts at
/// [top].
Rect _part(double left, double right, {double top = 0}) =>
    Rect.fromLTRB(left, top + 1, right, top + _bodyHeight - 1);

void _lookTests() {
  group('under another ink', () {
    testWidgets('a line without a colour of its own has the text colour, and '
        'so have its columns', (tester) async {
      useStageScreen(tester);
      // As a Material does for its children.
      await tester.pumpWidget(
        MotionStage(
          child: DefaultTextStyle(
            style: TextStyle(color: OsmlTokens.dark.color(.error)),
            child: _marquee(const [_apart]),
          ),
        ),
      );
      final rest = await stagePixels(tester);
      expect(rest.coloursIn(onStage(_part(0, 20))), contains(_textColour));

      await runFor(tester, const Duration(milliseconds: 5500));
      final onTheWay = await stagePixels(tester);
      // The text colour at 60% on the background.
      final column = Color.alphaBlend(
        _textColour.withValues(alpha: 0.6),
        OsmlTokens.dark.color(.background),
      );
      expect(
        onTheWay
            .coloursIn(onStage(_rightOfBox))
            .any((colour) => colourDistance(colour, column) < 0.02),
        isTrue,
      );
    });
  });
}

void _sizeTests() {
  for (final (what, line, room, size) in [
    (
      'without a limit to its room',
      const MarqueeLine(_long, style: _square),
      double.infinity,
      const Size(227.84, _bodyHeight),
    ),
    (
      'that fits only at the narrow width headlines are drawn at',
      const MarqueeLine('NIGHT TIDE', step: .display, style: _square),
      300.0,
      const Size(281.2, 49),
    ),
  ]) {
    testWidgets('a line $what is as wide as its text and never moves', (
      tester,
    ) async {
      await _pumpIn(tester, room, line);

      expect(tester.binding.hasScheduledFrame, isFalse);
      final drawn = tester.getSize(find.byType(Marquee));
      expect(drawn.width, closeTo(size.width, 0.1));
      expect(drawn.height, size.height);
    });
  }

  testWidgets('a line in exactly the width it takes never moves, in one pixel '
      'less it does', (tester) async {
    const line = MarqueeLine('Blue Sky', style: _square);
    await _pumpIn(tester, double.infinity, line);
    final width = tester.getSize(find.byType(Marquee)).width;
    expect(width, closeTo(113.92, 0.1));

    await _pumpIn(tester, width, line);
    expect(tester.binding.hasScheduledFrame, isFalse);

    await _pumpIn(tester, width - 1, line);
    expect(tester.binding.hasScheduledFrame, isTrue);
  });

  testWidgets('two lines too long are as wide as their room, one under the '
      'other, and grow with the text scale up to 130%', (tester) async {
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    // 19 and 16 px, at 130% 24 and 21 px, and 2 px between them.
    for (final (scale, height) in [(1.0, 37.0), (1.3, 47.0), (2.0, 47.0)]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await tester.pumpWidget(
        const MotionStage(
          child: Marquee(
            spacing: 2,
            lines: [
              MarqueeLine(_long, style: _square),
              MarqueeLine(_long, step: .detail, style: _square),
            ],
          ),
        ),
      );

      final drawn = tester.getSize(find.byType(Marquee));
      expect(drawn.width, 120, reason: 'at $scale');
      expect(drawn.height, height, reason: 'at $scale');
    }
  });
}

void _positionTests() {
  testWidgets('a long line rests on its start, glides left and is followed by '
      'its own start after the gap', (tester) async {
    final rest = await _after(tester, const Duration(seconds: 2), [_long]);
    expect(_letterIn(rest, _part(0, 120)), closeTo(0, 0.6));

    // 187 px on: the last letter, then the first one 56 px behind it.
    final round = await _after(tester, const Duration(milliseconds: 11750), [
      _long,
    ]);
    expect(_letterIn(round, _part(0, 60)), closeTo(26.6, 0.6));
    expect(_letterIn(round, _part(60, 120)), closeTo(96.84, 0.6));
  });

  testWidgets('a line in a larger step scrolls faster by as much', (
    tester,
  ) async {
    useStageScreen(tester);
    // 15.82 px letters: 24.44 px/s, and 6.11 px while it speeds up.
    await tester.pumpWidget(
      const MotionStage(
        child: Marquee(
          lines: [MarqueeLine(_long, step: .title, style: _square)],
        ),
      ),
    );
    await runFor(tester, const Duration(milliseconds: 9500));
    final pixels = await stagePixels(tester);

    // The last letter starts at 237.3 px and has gone 152.76 px. The marks at
    // the left side reach a little into the box.
    expect(_letterIn(pixels, _part(20, 120)), closeTo(84.5, 0.6));
  });

  testWidgets('a line in a smaller step scrolls as fast as one in body', (
    tester,
  ) async {
    useStageScreen(tester);
    await tester.pumpWidget(
      const MotionStage(
        child: Marquee(
          lines: [MarqueeLine(_long, step: .detail, style: _square)],
        ),
      ),
    );
    await runFor(tester, const Duration(milliseconds: 9500));
    final pixels = await stagePixels(tester);

    // 12.66 px letters: the last starts at 189.9 px and has gone 137.5 px.
    expect(
      _letterIn(pixels, const Rect.fromLTRB(20, 1, 120, 15)),
      closeTo(52.4, 0.6),
    );
  });
}

void _rightToLeftTests() {
  // As wide as [_long], its first letter at the right end. A Hebrew letter is
  // drawn as a hollow box, this much inside of the square.
  const hebrew = 'א              ב';
  const inset = 1.3;

  testWidgets('a long right-to-left line rests on its start, glides right to '
      'its end and is followed by its own start', (tester) async {
    final rest = await _after(tester, const Duration(seconds: 2), [hebrew]);
    expect(_letterIn(rest, _part(0, 120)), closeTo(105.76 + inset, 0.6));

    // 107.84 px on, as much as did not fit.
    final end = await _after(tester, const Duration(milliseconds: 8152), [
      hebrew,
    ]);
    expect(_letterIn(end, _part(0, 120)), closeTo(inset, 0.6));

    // 187 px on: the last letter, and the first one 56 px behind it.
    final round = await _after(tester, const Duration(milliseconds: 11750), [
      hebrew,
    ]);
    expect(_letterIn(round, _part(0, 60)), closeTo(8.92 + inset, 0.6));
    expect(_letterIn(round, _part(60, 120)), closeTo(79.16 + inset, 0.6));
  });

  testWidgets('a Hebrew title that ends in a Latin word rests on its Hebrew '
      'start', (tester) async {
    final rest = await _after(tester, const Duration(seconds: 2), [
      'אב              C',
    ]);

    // Two letters, up to the right side.
    expect(_letterIn(rest, _part(0, 120)), closeTo(91.52 + inset, 0.6));
  });

  testWidgets('beside a right-to-left line a column stands at the left, and at '
      'the right only once its start has left the box', (tester) async {
    for (final (milliseconds, right, what) in [
      (2000, false, 'at rest nothing runs on to the right'),
      // 170.5 px on.
      (11000, true, 'in motion text runs on at both sides'),
      // 231 px on: the gap is at the right side.
      (13750, false, 'behind the end of the text is nothing'),
    ]) {
      final pixels = await _after(
        tester,
        Duration(milliseconds: milliseconds),
        [hebrew],
      );

      final leftColours = pixels.coloursIn(onStage(_leftOfBox));
      final rightColours = pixels.coloursIn(onStage(_rightOfBox));
      expect(leftColours.any(isInk), isTrue, reason: what);
      expect(rightColours.any(isInk), right, reason: what);
    }
  });
}

void _columnTests() {
  testWidgets('a column stands at each side where text runs on, and no letter '
      'leaves the box', (tester) async {
    for (final (milliseconds, left, what) in [
      (2000, false, 'at rest nothing runs on to the left'),
      // 170.5 px on: the first letter comes in across the right side.
      (11000, true, 'in motion text runs on at both sides'),
      // 231 px on: the gap is at the left side.
      (13750, false, 'behind the end of the text is nothing'),
    ]) {
      final pixels = await _after(
        tester,
        Duration(milliseconds: milliseconds),
        [_long],
      );

      final leftColours = pixels.coloursIn(onStage(_leftOfBox));
      final rightColours = pixels.coloursIn(onStage(_rightOfBox));
      expect(leftColours.any(isInk), left, reason: what);
      expect(rightColours.any(isInk), isTrue, reason: what);
      expect(leftColours, isNot(contains(_textColour)), reason: what);
      expect(rightColours, isNot(contains(_textColour)), reason: what);
    }
  });

  for (final (what, step, fromBox, past) in [
    ('text', OsmlType.body, 4.0, 0.0),
    ('larger text', OsmlType.title, 4.0, 0.0),
    ('a headline', OsmlType.display, 6.0, 2.0),
  ]) {
    testWidgets('the columns beside $what stand $fromBox px outside the box '
        'along the whole line, and its letters are cut $past px outside', (
      tester,
    ) async {
      final pixels = await _onTheWay(tester, 'ABCDEFGHIJKLMNOPQRST', step);
      final letters = pixels.boundsOf(
        onStage(const Rect.fromLTRB(-20, 0, 140, 60)),
        (color) => color == _textColour,
      )!;
      expect(letters.left - stageCorner.dx, -past);
      expect(letters.right - stageCorner.dx, 120 + past);

      final columns = await _onTheWay(tester, _apart, step);
      for (final (side, middle) in [
        (_leftHalf, -fromBox),
        (_rightHalf, 120 + fromBox),
      ]) {
        final column = columns.boundsOf(onStage(side), isInk)!;
        expect(column.center.dx - stageCorner.dx, closeTo(middle, 0.3));

        // It covers the letters, but for the room in a ':', and ends less than
        // a mark above and below them.
        expect(letters.top - column.top, inInclusiveRange(-2, 6));
        expect(column.bottom - letters.bottom, inInclusiveRange(-2, 6));
        final third = letters.height / 3;
        for (var i = 0; i < 3; i++) {
          final top = letters.top + i * third;
          final part = Rect.fromLTRB(
            column.left,
            top,
            column.right,
            top + third,
          );
          expect(columns.coloursIn(part).any(isInk), isTrue, reason: 'part $i');
        }
      }
    });
  }

  testWidgets('a column grows with the text', (tester) async {
    Future<double> height(OsmlType step) async {
      final columns = await _onTheWay(tester, _apart, step);
      return columns.boundsOf(onStage(_rightHalf), isInk)!.height;
    }

    // 15.82 px letters beside 14.24 px ones.
    expect(await height(.title) / await height(.body), closeTo(1.11, 0.06));
  });
}

/// Two letters so far apart that both ends of the box are between them, once
/// [_onTheWay].
const _apart = 'A                    B';

const _leftHalf = Rect.fromLTRB(-20, 0, 60, 60);
const _rightHalf = Rect.fromLTRB(60, 0, 140, 60);

/// Shows [text] in [step] on a stage of its own, 2.5 s after it has begun to
/// glide.
Future<PaintedPixels> _onTheWay(
  WidgetTester tester,
  String text,
  OsmlType step,
) async {
  useStageScreen(tester);
  await tester.pumpWidget(
    MotionStage(
      key: UniqueKey(),
      child: Marquee(
        lines: [MarqueeLine(text, step: step, style: _square)],
      ),
    ),
  );
  await runFor(tester, const Duration(milliseconds: 5500));
  return stagePixels(tester);
}

void _printTests() {
  final ink = OsmlTokens.dark.color(.secondInk);
  final line = MarqueeLine(
    'NIGHT TIDE',
    step: .display,
    style: _square,
    print: (text) => Transform.translate(
      offset: const Offset(4, 12),
      child: Text(text, style: TextStyle(fontSize: 38, height: 1, color: ink)),
    ),
  );

  testWidgets('a line with a print of its own is drawn by it, scrolling and '
      'cut', (tester) async {
    useStageScreen(tester);
    Future<Rect> printed({required bool motion}) async {
      await tester.pumpWidget(
        MotionStage(
          motion: motion,
          child: Marquee(lines: [line]),
        ),
      );
      await runFor(tester, const Duration(seconds: 1));
      final pixels = await stagePixels(tester);
      const screen = Rect.fromLTRB(0, 0, 400, 200);
      expect(pixels.coloursIn(screen), isNot(contains(_textColour)));
      return pixels
          .boundsOf(screen, (color) => color == ink)!
          .shift(-stageCorner);
    }

    final scrolling = await printed(motion: true);
    expect(scrolling.left, 4);
    expect(scrolling.right, 122);
    // The line is 49 px high: what is printed below it is not clipped.
    expect(scrolling.bottom, 50.5);

    await printed(motion: false);
    expect(find.text('NIG…'), findsOneWidget);
  });
}

void _cutTests() {
  testWidgets('a title in a right-to-left script is cut to as many letters as '
      'have room', (tester) async {
    useStageScreen(tester);
    await tester.pumpWidget(
      const MotionStage(
        motion: false,
        child: Marquee(lines: [MarqueeLine('אבגדהוזחט', style: _square)]),
      ),
    );

    // Nine letters are 128.16 px wide; seven and the sign are 113.92.
    expect(find.text('אבגדהוז…'), findsOneWidget);
  });
}

void _twoLineTests() {
  const second = _bodyHeight;

  testWidgets('the shorter of two lines waits for the longer one and starts '
      'again with it', (tester) async {
    final waiting = await _after(tester, const Duration(milliseconds: 15500), [
      _long,
      _shorter,
    ]);
    expect(_letterIn(waiting, _part(0, 120, top: second)), closeTo(0, 0.6));

    // 2.748 s after both have started to glide again: 54.96 px on.
    final again = await _after(tester, const Duration(milliseconds: 22150), [
      _long,
      _shorter,
    ]);
    expect(_letterIn(again, _part(0, 120, top: second)), closeTo(73.2, 0.6));
  });

  testWidgets('the longer of two lines sets the timeline when it is the '
      'second', (tester) async {
    final pixels = await _after(tester, const Duration(seconds: 13), [
      _shorter,
      _long,
    ]);

    // 214.5 px on: its start comes round at 69.34.
    expect(_letterIn(pixels, _part(30, 120, top: second)), closeTo(69.3, 0.6));
  });

  testWidgets('a line that fits stands still under one that scrolls', (
    tester,
  ) async {
    // 143 px on: the last letter of the long line.
    final pixels = await _after(tester, const Duration(milliseconds: 9750), [
      _long,
      'E',
    ]);

    expect(_letterIn(pixels, _part(0, 120)), closeTo(70.6, 0.6));
    expect(_letterIn(pixels, _part(0, 120, top: second)), closeTo(0, 0.6));
    // Clear of the columns beside the line above.
    const below = Offset(0, _bodyHeight + 3);
    for (final side in [_leftOfBox, _rightOfBox]) {
      final area = side.shift(below);
      expect(pixels.coloursIn(onStage(area)).any(isInk), isFalse);
    }
  });
}

void _rebuildTests() {
  testWidgets('a rebuild with the same text goes on, a new text starts from '
      'its rest', (tester) async {
    useStageScreen(tester);
    Future<void> pump(MarqueeLine line) =>
        tester.pumpWidget(MotionStage(child: Marquee(lines: [line])));
    final muted = TextStyle(color: OsmlTokens.dark.color(.textMuted));

    await pump(const MarqueeLine(_long, style: _square));
    await runFor(tester, const Duration(milliseconds: 9750));
    await pump(MarqueeLine(_long, style: _square.merge(muted)));
    final same = await stagePixels(tester);
    expect(_letterIn(same, _part(0, 120)), closeTo(70.6, 0.6));
    expect(
      same.coloursIn(onStage(_part(0, 120))),
      contains(OsmlTokens.dark.color(.textMuted)),
    );

    await pump(const MarqueeLine(' F             G', style: _square));
    await runFor(tester, const Duration(milliseconds: 2900));
    final other = await stagePixels(tester);
    expect(_letterIn(other, _part(0, 120)), closeTo(14.24, 0.6));
  });
}

void _readingTests() {
  const title = 'Symphony No. 5 in C Minor';
  const artist = 'The Philharmonic Orchestra';

  for (final (what, motion, time) in [
    ('at rest', true, Duration.zero),
    ('while its start comes round again', true, Duration(seconds: 18)),
    ('cut', false, Duration.zero),
  ]) {
    testWidgets('a screen reader reads each whole text once, $what', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        MotionStage(motion: motion, child: _marquee(const [title, artist])),
      );
      await runFor(tester, time);

      final read = [
        for (final node in tester.semantics.simulatedAccessibilityTraversal())
          if (node.label.isNotEmpty) node.label,
      ];
      expect(read.join('\n'), '$title\n$artist');
      semantics.dispose();
    });
  }
}
