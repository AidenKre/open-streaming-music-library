import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/line_look.dart';
import 'package:frontend/ui/design/progress_bar.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import 'print_piece.dart';
import 'slider_rig.dart';

/// The first ink, up to the value.
bool _blue(int red, int green, int blue) =>
    blue > 120 && red < 60 && green < 60;

/// The second ink.
bool _red(int red, int green, int blue) => red > 120 && green < 60 && blue < 60;

/// The dashes from the value on.
bool _white(int red, int green, int blue) =>
    red > 60 && green > 60 && blue > 60;

/// The dashes are white, which the handle and the second ink do not mix to.
final _inks = OsmlTokens(
  color: (token) =>
      token == .borderStrong ? const Color(0xFFFFFFFF) : plainInks.color(token),
);

/// Both parts that draw the line, by name.
final _parts = <String, Widget Function(double? value, LineLook look)>{
  'progress bar': (value, look) =>
      ProgressBar(label: 'Downloading', value: value, look: look),
  'slider': (value, look) => silentSlider('Position', value, look: look),
};

/// Draws [part] on a line 200 pixels wide.
Future<Painting> _paint(WidgetTester tester, Widget part) async {
  await pumpPiece(tester, part, width: 200, tokens: _inks);
  return paintingOf(tester);
}

void main() {
  setUpAll(loadAppFonts);

  _filledTests();
  _unknownTests();
  _updateTests();
  _screenReaderTests();
}

void _filledTests() {
  for (final MapEntry(key: name, value: part) in _parts.entries) {
    for (final look in LineLook.values) {
      testWidgets('a ${look.name} $name has signs up to its value and dashes '
          'from there to the end', (tester) async {
        // From the value to about where the last sign ends.
        final toSignsEnd = look == .fine ? 0 : -5;
        final half = await _paint(tester, part(0.5, look));
        final signs = half.boundsOf(_blue)!;
        expect(signs.left, closeTo(-3, 3));
        expect(signs.right, closeTo(100 + toSignsEnd, 7));
        final dashes = half.boundsOf(_white)!;
        expect(dashes.left, closeTo(112, 11));
        expect(dashes.right, closeTo(196, 11));
        expect(half.boundsOf(_red), look == .typed ? isNotNull : isNull);

        final empty = await _paint(tester, part(0, look));
        expect(empty.boundsOf(_blue), isNull);
        expect(empty.boundsOf(_red), isNull);
        expect(empty.boundsOf(_white)!.width, greaterThan(170));

        final full = await _paint(tester, part(1, look));
        expect(full.boundsOf(_blue)!.right, closeTo(200 + toSignsEnd, 7));
        expect(full.boundsOf(_white), isNull);
      });
    }
  }

  testWidgets('a fine line has signs up to the value itself, and dashes from '
      'its start while it is empty', (tester) async {
    final bar = _parts['progress bar']!;
    final half = await _paint(tester, bar(0.5, .fine));
    // The middle of the last sign is at the value.
    expect(half.boundsOf(_blue)!.right, closeTo(102.5, 1.5));

    final empty = await _paint(tester, bar(0, .fine));
    expect(empty.boundsOf(_white)!.left, closeTo(-1.5, 1.5));
  });

  testWidgets('a value past an end is drawn as that end', (tester) async {
    for (final part in _parts.values) {
      final empty = await _paint(tester, part(0, .thin));
      expect(
        (await _paint(tester, part(-0.2, .thin))).looksLike(empty),
        isTrue,
      );

      final full = await _paint(tester, part(1, .thin));
      expect((await _paint(tester, part(1.2, .thin))).looksLike(full), isTrue);
    }
  });
}

void _unknownTests() {
  for (final MapEntry(key: name, value: part) in _parts.entries) {
    testWidgets('an unknown value of a $name is drawn along the whole line, '
        'unlike none and unlike all', (tester) async {
      for (final look in LineLook.values) {
        final unknown = await _paint(tester, part(null, look));

        for (var left = 0.0; left < 200; left += 40) {
          final fifth = Rect.fromLTWH(left, -20, 40, 90);
          expect(
            unknown.boundsOf(_blue, within: fifth),
            isNotNull,
            reason: '${look.name}, from $left',
          );
        }
        expect(unknown.boundsOf(_white), isNull);
        for (final value in [0.0, 1.0]) {
          final known = await _paint(tester, part(value, look));
          expect(known.looksLike(unknown), isFalse, reason: '$value');
        }
      }
    });
  }
}

void _updateTests() {
  testWidgets('a line that changes is painted as a new one is', (tester) async {
    for (final part in _parts.values) {
      for (final (value, look) in [
        (0.6, LineLook.thin),
        (null, LineLook.thin),
        (0.3, LineLook.typed),
      ]) {
        await _paint(tester, part(0.3, .thin));
        final changed = await _paint(tester, part(value, look));

        await tester.pumpWidget(const SizedBox());
        final fresh = await _paint(tester, part(value, look));
        expect(changed.looksLike(fresh), isTrue, reason: '$value, $look');
      }
    }
  });

  testWidgets('a line in a layer of its own changes its inks with the theme', (
    tester,
  ) async {
    // Without a layer of its own the ground would repaint the line too.
    const bar = RepaintBoundary(
      child: ProgressBar(label: 'Downloading', value: 0.5),
    );
    await pumpPiece(tester, bar, tokens: OsmlTokens.dark);
    await pumpPiece(tester, bar, tokens: OsmlTokens.light);
    final changed = await paintingOf(tester);

    await tester.pumpWidget(const SizedBox());
    await pumpPiece(tester, bar, tokens: OsmlTokens.light);
    expect(changed.looksLike(await paintingOf(tester)), isTrue);
  });
}

void _screenReaderTests() {
  testWidgets('a screen reader hears what is under way and the percent', (
    tester,
  ) async {
    for (final (value, percent) in [
      (0.0, '0%'),
      (0.29, '29%'),
      (1.2, '100%'),
    ]) {
      await pumpPiece(tester, ProgressBar(label: 'Downloading', value: value));
      expect(spokenAs('Downloading').value, percent);
    }
  });

  testWidgets('with unknown progress a screen reader hears no percent', (
    tester,
  ) async {
    await pumpPiece(
      tester,
      const ProgressBar(label: 'Downloading', value: null),
    );

    final spoken = spokenAs('Downloading');
    expect(spoken.label, 'Downloading');
    expect(spoken.value, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
