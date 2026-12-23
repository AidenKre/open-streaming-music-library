import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import 'print_piece.dart';

final _display = find.byType(Display);

/// How wide the letters of 'Library' are drawn in each step that titles use.
const _libraryWidths = {
  OsmlType.headingCompact: 55.9,
  OsmlType.heading: 68.4,
  OsmlType.displaySmall: 87.0,
  OsmlType.displayCompact: 99.5,
  OsmlType.display: 118.1,
  OsmlType.displayLarge: 167.8,
  OsmlType.displayPlayer: 192.7,
};

List<String> _textsOf(WidgetTester tester) => [
  for (final line in linesOf(tester, _display)) line.text,
];

bool _letters(int red, int green, int blue) => green > 200 && blue < 60;
bool _secondPrint(int red, int green, int blue) => red > 120 && green < 100;
bool _anyRed(int red, int green, int blue) => red > 60;
bool _anyGreen(int red, int green, int blue) => green > 60;
bool _errorLetters(int red, int green, int blue) => blue > 200 && green < 60;
bool _anyInk(int red, int green, int blue) => red > 150 || green > 150;

void main() {
  setUpAll(loadAppFonts);

  _wrapTests();
  _cutTests();
  _parentTests();
  _textScaleTests();
  _semanticsTests();
  _inkTests();
  _updateTests();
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

void _cutTests() {
  testWidgets('a title is cut on its last line where its narrow letters no '
      'longer fit', (tester) async {
    // 12 letters of 12.43 pixels fit, the last of them the '…'.
    Future<List<String>> linesAt(int? maxLines) async {
      await pumpPiece(
        tester,
        Display('Salt and Signal', step: .displaySmall, maxLines: maxLines),
        width: 151,
      );
      return _textsOf(tester);
    }

    expect(await linesAt(1), ['SALT AND SI']);
    expect(await linesAt(2), ['SALT AND', 'SIGNAL']);
    expect(await linesAt(null), ['SALT AND', 'SIGNAL']);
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

void _textScaleTests() {
  testWidgets('each step grows with the text up to 130%', (tester) async {
    for (final MapEntry(key: step, value: width) in _libraryWidths.entries) {
      final title = Display('Library', step: step);
      final sizes = <Size>[];
      for (final scale in [1.0, 1.3, 2.0]) {
        await pumpPiece(tester, title, textScale: scale);
        sizes.add(tester.getSize(_display));
      }
      final [plain, larger, largest] = sizes;

      expect(plain.width, closeTo(width, 0.1), reason: step.name);
      expect(larger.width, closeTo(width * 1.3, 0.1), reason: step.name);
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
  testWidgets('a title above the steps of a section is printed again in the '
      'second ink', (tester) async {
    for (final step in _libraryWidths.keys) {
      await pumpPiece(
        tester,
        Display('Library', step: step),
        tokens: plainInks,
      );
      final painting = await paintingOf(tester);

      expect(painting.boundsOf(_letters), isNotNull, reason: step.name);
      final again = switch (step) {
        .headingCompact || .heading => painting.boundsOf(_anyRed),
        _ => painting.boundsOf(_secondPrint),
      };
      expect(
        again,
        step.index > OsmlType.heading.index ? isNotNull : isNull,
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
}

void _updateTests() {
  testWidgets('a title that changes is painted as a new one is', (
    tester,
  ) async {
    const first = Display('Library', step: .display);
    final [dark, light] = osmlThemes.values.toList();
    for (final (title, tokens) in [
      (const Display('Night Drive', step: .display), dark),
      (const Display('Library', step: .displayLarge), dark),
      (const Display('Library', step: .display, error: true), dark),
      (first, light),
    ]) {
      await pumpPiece(tester, first);
      final before = await paintingOf(tester);
      await pumpPiece(tester, title, tokens: tokens);
      final changed = await paintingOf(tester);

      await tester.pumpWidget(const SizedBox());
      await pumpPiece(tester, title, tokens: tokens);
      expect(changed.looksLike(await paintingOf(tester)), isTrue);
      expect(changed.looksLike(before), isFalse);
    }
  });
}
