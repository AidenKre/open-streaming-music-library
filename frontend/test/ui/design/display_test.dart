import 'dart:ui' show Image;

import 'package:flutter/widgets.dart' hide Image;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import 'print_piece.dart';

final _display = find.byType(Display);

final _titleSteps = [
  for (final step in OsmlType.values)
    if (step.typeface == .headline) step,
];

/// How wide the letters of 'Library' are in [step], and whether they are
/// printed twice; null for a step that no title uses.
({double width, bool twice})? _libraryIn(OsmlType step) => switch (step) {
  .label || .detail || .body || .title => null,
  .headingCompact => (width: 55.9, twice: false),
  .heading => (width: 68.4, twice: false),
  .displaySmall => (width: 87.0, twice: true),
  .displayEmptyCompact => (width: 93.2, twice: true),
  .displayCompact => (width: 99.5, twice: true),
  .displayChoiceList => (width: 111.9, twice: true),
  .display => (width: 118.1, twice: true),
  .displaySignIn => (width: 124.3, twice: true),
  .displayConnect => (width: 136.8, twice: true),
  .displaySignInCard => (width: 143.0, twice: true),
  .displayEmpty => (width: 155.4, twice: true),
  .displayLarge => (width: 167.8, twice: true),
  .displayPlayer => (width: 192.7, twice: true),
};

List<String> _textsOf(WidgetTester tester) => [
  for (final line in linesOf(tester, _display)) line.text,
];

bool _letters(int red, int green, int blue) => green > 200 && blue < 60;
bool _secondPrint(int red, int green, int blue) => red > 120 && green < 100;
bool _anyRed(int red, int green, int blue) => red > 60;
bool _anyGreen(int red, int green, int blue) => green > 60;
bool _errorLetters(int red, int green, int blue) => blue > 200 && green < 60;
bool _tonerMissing(int red, int green, int blue) => blue < 200;
bool _anyInk(int red, int green, int blue) => red > 150 || green > 150;

void main() {
  setUpAll(loadAppFonts);

  _wrapTests();
  _alignTests();
  _cutTests();
  _parentTests();
  _textScaleTests();
  _semanticsTests();
  _inkTests();
  _emptyTests();
  _slipTests();
  _updateTests();
  _imageTests();
}

void _wrapTests() {
  testWidgets('a title wraps where its narrow letters no longer fit', (
    tester,
  ) async {
    const title = Display('Salt and Signal', step: .displaySmall);

    // 186.5 pixels as it is drawn, 252 in the font's own width.
    await pumpPiece(tester, title, width: 190);
    expect(_textsOf(tester), ['SALT AND SIGNAL']);

    await pumpPiece(tester, title, width: 183);
    expect(_textsOf(tester), ['SALT AND', 'SIGNAL']);
  });

  testWidgets('one line is as high as a line of its step, the next one stands '
      '1.1 of the type size below it', (tester) async {
    await pumpPiece(
      tester,
      const Display('Night Drive', step: .display),
      width: 176,
    );

    final [first, second] = linesOf(tester, _display);
    expect(second.rect.top - first.rect.top, closeTo(41.8, 0.6));
    expect(second.rect.left, first.rect.left);
    expect(first.rect.top, closeTo(0, 1));
    expect(tester.getSize(_display).height, closeTo(91.2, 1));
  });
}

void _alignTests() {
  testWidgets('the lines of a wrapped title stand and are painted at the left, '
      'or round the middle of its box when it is centred', (tester) async {
    const text = 'Set stream quality to 256 kbps?';
    for (final (title, lefts) in const [
      (Display(text, step: .displaySmall), [0.0, 0.0, 0.0]),
      (
        Display(text, step: .displaySmall, textAlign: .center),
        [22.9, 22.9, 29.1],
      ),
    ]) {
      await pumpPiece(tester, title, width: 170, tokens: plainInks);
      final painting = await paintingOf(tester);

      expect(_textsOf(tester), ['SET STREAM', 'QUALITY TO', '256 KBPS?']);
      expect(tester.getSize(_display).width, closeTo(170, 0.1));
      for (final (i, line) in linesOf(tester, _display).indexed) {
        expect(line.rect.left, closeTo(lefts[i], 0.2), reason: line.text);
        // Across the whole box, but clear of the lines above and below.
        final across = Rect.fromCenter(
          center: Offset(85, line.rect.center.dy),
          width: 230,
          height: 14,
        );
        final painted = painting.boundsOf(_letters, within: across)!;
        expect(painted.left, closeTo(line.rect.left, 4), reason: line.text);
        expect(painted.right, closeTo(line.rect.right, 4), reason: line.text);
      }
    }
  });
}

void _cutTests() {
  testWidgets('a title is cut on its last line after the last whole word that '
      'fits with the ellipsis, in a word only when that is too long for the '
      'line', (tester) async {
    // 12 letters of 12.43 pixels fit, the last of them the '…'.
    for (final (text, maxLines, lines) in const [
      ('Salt and Signal', 1, ['SALT AND…']),
      ('Salt and Signal', 2, ['SALT AND', 'SIGNAL']),
      ('Salt and Signal', null, ['SALT AND', 'SIGNAL']),
      // 11 letters fit in front of the '…', 12 do not.
      ('Salt and Sea Shanties', 1, ['SALT AND…']),
      ('Salt and So Forth', 1, ['SALT AND SO…']),
      // The last letter that fits is the space after a word.
      ('Night Glass Signal', 1, ['NIGHT GLASS…']),
      ('Lost Signal Salt', 1, ['LOST SIGNAL…']),
      ('One Two Six Signal', 1, ['ONE TWO SIX…']),
      ('Night Dive Signal', 1, ['NIGHT DIVE…']),
      ('Extraordinarily Long', 1, ['EXTRAORDINA…']),
      ('Extraordinarily', 1, ['EXTRAORDINA…']),
      // A word too long for a line begins on the one before it.
      ('The Extraordinarily Long Title', 2, ['THE EXTRAORD', 'INARILY…']),
      (
        'A Supercalifragilisticexpialidocious Song',
        2,
        ['A SUPERCALIF', 'RAGILISTICE…'],
      ),
      ('Salt\nand Signal and Sea', 2, ['SALT', 'AND SIGNAL…']),
    ]) {
      await pumpPiece(
        tester,
        Display(text, step: .displaySmall, maxLines: maxLines),
        width: 151,
      );

      expect(_textsOf(tester), lines, reason: '$text in $maxLines lines');
      final box = tester.getSize(_display);
      for (final line in linesOf(tester, _display)) {
        expect(line.rect.right, lessThanOrEqualTo(box.width), reason: text);
      }
    }
  });

  testWidgets('a title that was cut is whole again where it has room', (
    tester,
  ) async {
    const title = Display('Salt and Signal', step: .displaySmall, maxLines: 1);
    for (final (width, text) in [
      (100.0, 'SALT…'),
      (190.0, 'SALT AND SIGNAL'),
      (151.0, 'SALT AND…'),
    ]) {
      await pumpPiece(tester, const IntrinsicWidth(child: title), width: width);
      expect(_textsOf(tester), [text]);
    }

    // Also in a box that does not change with the title.
    const box = Size(151, 40);
    for (final (text, line) in const [
      ('Salt and Signal', 'SALT AND…'),
      ('Night Drive', 'NIGHT DRIVE'),
    ]) {
      await pumpPiece(
        tester,
        SizedBox.fromSize(
          size: box,
          child: Display(text, step: .displaySmall, maxLines: 1),
        ),
      );
      expect(_textsOf(tester), [line]);
    }
  });

  testWidgets('a title without a limit shows every line, one with a limit '
      'takes the room of that many', (tester) async {
    Future<double> heightAt(int? maxLines) async {
      await pumpPiece(
        tester,
        Display('One two three four', step: .display, maxLines: maxLines),
        width: 90,
      );
      return tester.getSize(_display).height;
    }

    expect(await heightAt(null), closeTo(174.8, 1.5));
    expect(_textsOf(tester), ['ONE', 'TWO', 'THREE', 'FOUR']);
    expect(await heightAt(2), closeTo(91.2, 1));
  });

  testWidgets('every line a title may take is painted', (tester) async {
    await pumpPiece(
      tester,
      const Display('One two three four', step: .display, maxLines: 2),
      width: 90,
      tokens: plainInks,
    );

    final letters = (await paintingOf(tester)).boundsOf(_letters)!;
    expect(letters.bottom, inInclusiveRange(65, 92));
  });

  testWidgets('the accents and the feet of a title that is cut are painted '
      'whole', (tester) async {
    Future<Rect> inkOf(String text) async {
      await pumpPiece(
        tester,
        Display(text, step: .displayLarge, maxLines: 1),
        width: 420,
        tokens: plainInks,
      );
      return (await paintingOf(tester)).boundsOf(_anyInk)!;
    }

    final whole = await inkOf('ÉÇÅQÉÇÅQÉÇÅQ');
    final cut = await inkOf('ÉÇÅQÉÇÅQÉÇÅQÉÇÅQÉÇÅQÉÇÅQ');

    expect(cut.top, closeTo(whole.top, 1.5));
    expect(cut.bottom, closeTo(whole.bottom, 1.5));
  });
}

void _parentTests() {
  testWidgets(
    'a parent that asks for the size of a title gets the narrow one',
    (tester) async {
      const title = Display('Salt and Signal', step: .displaySmall);

      await pumpPiece(tester, const IntrinsicWidth(child: title));
      expect(tester.getSize(_display).width, closeTo(186.5, 0.1));
      expect(_textsOf(tester), ['SALT AND SIGNAL']);

      for (final (width, height) in [(183.0, 67.2), (190.0, 36.4)]) {
        await pumpPiece(
          tester,
          const IntrinsicHeight(child: title),
          width: width,
        );
        expect(tester.getSize(_display).height, closeTo(height, 1));
      }
    },
  );
}

/// The widths of the letters are rounded, by more in a larger type.
Matcher _near(double width) => closeTo(width, width / 1000);

void _textScaleTests() {
  testWidgets('each step grows with the text up to 130%', (tester) async {
    for (final step in _titleSteps) {
      final width = _libraryIn(step)!.width;
      final title = Display('Library', step: step);
      final sizes = <Size>[];
      for (final scale in [1.0, 1.3, 2.0]) {
        await pumpPiece(tester, title, textScale: scale);
        sizes.add(tester.getSize(_display));
      }
      final [plain, larger, largest] = sizes;

      expect(plain.width, _near(width), reason: step.name);
      expect(larger.width, _near(width * 1.3), reason: step.name);
      expect(largest, larger, reason: step.name);
    }
  });

  testWidgets('at a larger text a title wraps and all of it stands in its '
      'box', (tester) async {
    for (final (scale, lines) in [
      (1.0, ['SALT AND SIGNAL']),
      (1.3, ['SALT AND', 'SIGNAL']),
      (2.0, ['SALT AND', 'SIGNAL']),
    ]) {
      await pumpPiece(
        tester,
        const Display('Salt and Signal', step: .displaySmall),
        width: 200,
        textScale: scale,
      );

      expect(_textsOf(tester), lines);
      final box = (Offset.zero & tester.getSize(_display)).inflate(1);
      expect(box.width, lessThanOrEqualTo(202));
      for (final line in linesOf(tester, _display)) {
        expect(box.expandToInclude(line.rect), box, reason: '$scale');
      }
    }
  });
}

void _semanticsTests() {
  testWidgets('a screen reader reads a title once, whole and as it is written, '
      'as a heading', (tester) async {
    final handle = tester.ensureSemantics();
    for (final error in [false, true]) {
      await pumpPiece(
        tester,
        Display(
          'Salt and Signal',
          step: .displaySmall,
          maxLines: 1,
          error: error,
        ),
        width: 100,
      );

      expect(tester.semantics.simulatedAccessibilityTraversal(), [
        isSemantics(label: 'Salt and Signal', isHeader: true),
      ]);
    }
    handle.dispose();
  });
}

void _inkTests() {
  testWidgets('the letters of a title are painted as wide as its box', (
    tester,
  ) async {
    for (final step in _titleSteps) {
      // The end of an error is not dragged off.
      await pumpPiece(
        tester,
        Display('Library', step: step, error: true),
        tokens: plainInks,
      );
      final letters = (await paintingOf(tester)).boundsOf(_errorLetters)!;

      expect(letters.left, closeTo(0, 5), reason: step.name);
      expect(
        letters.right,
        closeTo(tester.getSize(_display).width, 5),
        reason: step.name,
      );
    }
  });

  testWidgets('a title above the steps of a section is printed again in the '
      'second ink', (tester) async {
    for (final step in _titleSteps) {
      final twice = _libraryIn(step)!.twice;
      await pumpPiece(
        tester,
        Display('Library', step: step),
        tokens: plainInks,
      );
      final painting = await paintingOf(tester);

      expect(painting.boundsOf(_letters), isNotNull, reason: step.name);
      expect(
        painting.boundsOf(twice ? _secondPrint : _anyRed),
        twice ? isNotNull : isNull,
        reason: step.name,
      );
    }
  });

  testWidgets('the letters of an error are in the error colour', (
    tester,
  ) async {
    await pumpPiece(
      tester,
      const Display('Library', step: .display, error: true),
      tokens: plainInks,
    );
    final painting = await paintingOf(tester);

    expect(painting.boundsOf(_errorLetters), isNotNull);
    expect(painting.boundsOf(_anyGreen), isNull);
  });

  testWidgets('toner is missing in the letters of a title', (tester) async {
    // So many that some speck hits a stem in full, however a system draws text.
    const letterCount = 40;
    for (final step in _titleSteps) {
      if (step == .headingCompact) continue;
      await pumpPiece(
        tester,
        Display('I' * letterCount, step: step, error: true),
        tokens: plainInks,
      );
      final painting = await paintingOf(tester);
      final letters = painting.boundsOf(_errorLetters)!;
      final pitch = tester.getSize(_display).width / letterCount;

      // Down the middle of each stem, clear of its two ends.
      final gaps = [
        for (var i = 0; i < letterCount; i++)
          painting.boundsOf(
            _tonerMissing,
            within: Rect.fromLTRB(
              (pitch * (i + 0.5)).floorToDouble(),
              letters.top + 4,
              (pitch * (i + 0.5)).floorToDouble() + 1,
              letters.bottom - 4,
            ),
          ),
      ];
      expect(gaps.nonNulls, isNotEmpty, reason: step.name);
    }
  });

  testWidgets('the end of a large title is dragged off', (tester) async {
    for (final (step, past) in [
      (OsmlType.display, lessThanOrEqualTo(1)),
      (OsmlType.displayEmpty, lessThanOrEqualTo(1)),
      (OsmlType.displayLarge, greaterThan(5)),
      (OsmlType.displayPlayer, greaterThan(5)),
    ]) {
      await pumpPiece(
        tester,
        Display('Library', step: step),
        tokens: plainInks,
      );
      final ink = (await paintingOf(tester)).boundsOf(_anyGreen)!;

      final width = tester.getSize(_display).width;
      expect(ink.right - width, past, reason: step.name);
    }
  });
}

void _emptyTests() {
  testWidgets('an empty title is painted in every step, with no letters', (
    tester,
  ) async {
    for (final step in _titleSteps) {
      for (final error in [false, true]) {
        await pumpPiece(
          tester,
          Display('', step: step, maxLines: 1, error: error),
          tokens: plainInks,
        );

        expect(tester.takeException(), isNull, reason: step.name);
        final painting = await paintingOf(tester);
        expect(painting.boundsOf(_anyInk), isNull, reason: step.name);
      }
    }
  });
}

void _slipTests() {
  testWidgets('the second print of a title moves by its slip, its letters '
      'stay', (tester) async {
    Future<(Rect, Rect)> inksOf(TitleSlip slip) async {
      await pumpPiece(
        tester,
        Display('Library', step: .display, slip: slip),
        tokens: plainInks,
      );
      final painting = await paintingOf(tester);
      return (painting.boundsOf(_secondPrint)!, painting.boundsOf(_letters)!);
    }

    final (second, letters) = await inksOf(.none);
    for (final (slip, offset) in const [
      (TitleSlip.right, Offset(1, 0)),
      (TitleSlip.rightAndDown, Offset(1, 1)),
      (TitleSlip.down, Offset(0, 1)),
      (TitleSlip.none, Offset.zero),
    ]) {
      final (moved, still) = await inksOf(slip);
      expect(moved.bottomRight, second.bottomRight + offset, reason: slip.name);
      expect(still.topLeft, letters.topLeft, reason: slip.name);
    }
  });

  test('a slip is held for half a second, and the four come in turn', () {
    expect(
      [
        for (final milliseconds in [0, 499, 500, 1300, 1999, 2000, 2600, 3900])
          TitleSlip.at(Duration(milliseconds: milliseconds)),
      ],
      const <TitleSlip>[
        .none, .none, .right, .rightAndDown, .down, .none, .right, .down, //
      ],
    );
  });
}

void _updateTests() {
  testWidgets('a title that changes is painted as a new one is', (
    tester,
  ) async {
    const first = Display('Night Drive', step: .display);
    final [dark, light] = osmlThemes.values.toList();
    for (final (title, tokens) in [
      (const Display('Library', step: .display), dark),
      (const Display('Night Drive', step: .displayLarge), dark),
      (const Display('Night Drive', step: .display, error: true), dark),
      (const Display('Night Drive', step: .display, textAlign: .center), dark),
      (first, light),
    ]) {
      await pumpPiece(tester, first, width: 176);
      final before = await paintingOf(tester);
      await pumpPiece(tester, title, width: 176, tokens: tokens);
      final changed = await paintingOf(tester);

      await tester.pumpWidget(const SizedBox());
      await pumpPiece(tester, title, width: 176, tokens: tokens);
      expect(changed.looksLike(await paintingOf(tester)), isTrue);
      expect(changed.looksLike(before), isFalse);
    }
  });

  testWidgets(
    'a title whose box changes its width is painted as a new one is',
    (tester) async {
      const title = Display(
        'Salt and Signal',
        step: .displaySmall,
        maxLines: 2,
      );
      for (final (before, after) in [(190.0, 151.0), (151.0, 190.0)]) {
        await pumpPiece(tester, title, width: before);
        final first = await paintingOf(tester);
        await pumpPiece(tester, title, width: after);
        final changed = await paintingOf(tester);

        await tester.pumpWidget(const SizedBox());
        await pumpPiece(tester, title, width: after);
        expect(changed.looksLike(await paintingOf(tester)), isTrue);
        expect(changed.looksLike(first), isFalse);
      }
    },
  );
}

/// The image [_display] draws when it is painted, the only thing it draws.
Image _imageOf(WidgetTester tester) {
  Image? drawn;
  expect(
    tester.renderObject(_display),
    paints..everything((method, arguments) {
      if (method == #drawImageRect) {
        expect(drawn, isNull);
        drawn = arguments.first as Image;
      }
      return method == #drawImageRect || method == #save || method == #restore;
    }),
  );
  return drawn!;
}

void _imageTests() {
  testWidgets('a title is printed once into an image in the pixels of the '
      'screen, and drawn from it until it changes', (tester) async {
    const title = Display('Library', step: .displayLarge);
    await pumpPiece(tester, title, width: 300);
    final image = _imageOf(tester);

    expect(_imageOf(tester), same(image));
    await pumpPiece(tester, title, width: 280);
    expect(_imageOf(tester), same(image));
    expect(image.debugDisposed, isFalse);

    await pumpPiece(tester, title, width: 280, pixelRatio: 2);
    final finer = _imageOf(tester);
    expect(finer.width, closeTo(image.width * 2, 2));
    expect(finer.height, closeTo(image.height * 2, 2));
    expect(image.debugDisposed, isTrue);

    // A slip that comes round again is not printed again.
    for (final slip in [...TitleSlip.values, TitleSlip.none]) {
      await pumpPiece(
        tester,
        Display('Library', step: .displayLarge, slip: slip),
        width: 280,
        pixelRatio: 2,
      );
      expect(_imageOf(tester) == finer, slip == .none);
    }

    await tester.pumpWidget(const SizedBox());
    expect(finer.debugDisposed, isTrue);
  });
}
