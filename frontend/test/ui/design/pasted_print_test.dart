// The two shifted prints and the glow under a cover that is pasted on the page.
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/pasted_print.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/image_ledger.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/painted_pixels.dart';
import 'print_stage.dart';

const _cover = Rect.fromLTWH(20, 20, 100, 100);

/// The colour of every print here.
const _ink = Color(0xFFC86428);

/// A print of 200 by 200 pixels that has ink only in [inked], given in the
/// pixels of a cover of 100 by 100.
ui.Image _print(Rect inked) {
  final recorder = ui.PictureRecorder();
  Canvas(recorder)
    ..scale(2)
    ..drawRect(inked, Paint()..color = _ink);
  final picture = recorder.endRecording();
  final image = picture.toImageSync(200, 200);
  picture.dispose();
  addTearDown(image.dispose);
  return image;
}

/// A print that says whether anything follows it.
class _FollowedPrint extends ValueNotifier<ui.Image?> {
  _FollowedPrint(super.value);

  bool get isFollowed => hasListeners;
}

/// Shows [print] pasted at [_cover], which draws nothing itself.
Future<PaintedPixels> _pixelsOf(
  WidgetTester tester,
  ValueListenable<ui.Image?> print, {
  OsmlTokens tokens = OsmlTokens.dark,
}) async {
  useScreen(tester, size: const Size(140, 140));
  await tester.pumpWidget(
    PrintStage(
      tokens: tokens,
      children: [
        Positioned.fromRect(
          rect: _cover,
          child: PastedPrint(print: print),
        ),
      ],
    ),
  );
  return stagePixels(tester);
}

/// Expects the pixel at [at], from the corner of the cover, to have the parts
/// [red], [green] and [blue], from 0 to 255.
void _expectColour(
  PaintedPixels pixels,
  Offset at,
  (double red, double green, double blue) parts, {
  required String reason,
}) {
  final place = _cover.topLeft + at & const Size(0.5, 0.5);
  final Color(:r, :g, :b) = pixels.pixelsIn(place).single.color;
  final (red, green, blue) = parts;
  expect(r * 255, closeTo(red, 1.5), reason: 'red of $reason');
  expect(g * 255, closeTo(green, 1.5), reason: 'green of $reason');
  expect(b * 255, closeTo(blue, 1.5), reason: 'blue of $reason');
}

void main() {
  _insideTests();
  _besideTests();
  _imageTests();
}

void _insideTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('on the cover each print adds the light of its ink to dark '
        'paper, out of place by its own few pixels, and only where there is '
        'ink, $theme', (tester) async {
      final print = ValueNotifier(_print(const Rect.fromLTWH(40, 40, 20, 20)));
      addTearDown(print.dispose);
      final pixels = await _pixelsOf(tester, print, tokens: tokens);

      // The paper is (9, 9, 11). An ink adds its strength times its colour, of
      // the light that is still missing.
      for (final (what, at, parts) in [
        ('bare paper', const Offset(10, 10), (9.0, 9.0, 11.0)),
        ('the paper at the edge', const Offset(-1, 50), (9.0, 9.0, 11.0)),
        // The blue one is moved by 4.8 and 3.6 pixels.
        ('blue alone', const Offset(64, 50), (66.2, 91.5, 151.7)),
        ('left of the blue one', const Offset(65, 50), (9.0, 9.0, 11.0)),
        // The mauve one is moved by -3.6 and 4.8 pixels.
        ('mauve alone', const Offset(36.5, 50), (99.3, 56.5, 97.1)),
        ('left of the mauve one', const Offset(35.5, 50), (9.0, 9.0, 11.0)),
        ('mauve at its foot', const Offset(42, 64), (99.3, 56.5, 97.1)),
        ('both and the glow', const Offset(50, 50), (161.7, 137.5, 191.1)),
      ]) {
        _expectColour(pixels, at, parts, reason: what);
      }
    });
  }

  testWidgets('the glow is soft: it reaches a little past the ink it belongs '
      'to', (tester) async {
    final print = ValueNotifier(_print(const Rect.fromLTWH(40, 40, 20, 20)));
    addTearDown(print.dispose);
    final pixels = await _pixelsOf(tester, print);

    // Above the ink, where neither of the shifted prints is.
    double redAt(double y) => pixels
        .pixelsIn(_cover.topLeft + Offset(48, y) & const Size(0.5, 0.5))
        .single
        .color
        .r;
    expect(redAt(40.5) * 255, inInclusiveRange(35, 55));
    expect(redAt(39) * 255, inInclusiveRange(12, 30));
    expect(redAt(35.5) * 255, closeTo(9, 0.5));
  });
}

void _besideTests() {
  // Ink up to every edge of the cover.
  final printed = {
    // Light on the dark page, which is (9, 9, 11).
    'dark': (
      blue: (66.2, 91.5, 151.7),
      mauve: (99.3, 56.5, 97.1),
      both: (135.5, 123.0, 188.1),
    ),
    // Ink on the white page.
    'light': (
      blue: (123.0, 149.2, 210.8),
      mauve: (195.6, 151.2, 192.0),
      both: (94.3, 88.5, 158.7),
    ),
  };
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets(
      'beside the cover the prints lie on the page as plates do, blue '
      'to the right, mauve to the left and both at the foot, $theme',
      (tester) async {
        final print = ValueNotifier(
          _print(const Rect.fromLTWH(0, 0, 100, 100)),
        );
        addTearDown(print.dispose);
        final pixels = await _pixelsOf(tester, print, tokens: tokens);

        final (:blue, :mauve, :both) = printed[theme]!;
        _expectColour(pixels, const Offset(104, 50), blue, reason: 'the right');
        _expectColour(
          pixels,
          const Offset(-3.5, 50),
          mauve,
          reason: 'the left',
        );
        _expectColour(pixels, const Offset(50, 103), both, reason: 'the foot');
        final page = tokens.color(.background);
        for (final bare in [
          const Rect.fromLTRB(106, 0, 120, 120),
          const Rect.fromLTRB(-20, 0, -5, 120),
          const Rect.fromLTRB(-20, -20, 120, -5),
          const Rect.fromLTRB(-20, 106, 120, 120),
        ]) {
          expect(pixels.coloursIn(bare.shift(_cover.topLeft)), {page});
        }
      },
    );
  }

  testWidgets('the glow stays on the cover in the light theme', (tester) async {
    // Its foot is bare, so that no other print stands above the cover.
    final print = ValueNotifier(_print(const Rect.fromLTWH(0, 0, 100, 50)));
    addTearDown(print.dispose);

    Future<Set<Color>> above(OsmlTokens tokens) async => (await _pixelsOf(
      tester,
      print,
      tokens: tokens,
    )).coloursIn(_cover.topLeft + const Offset(40, -2) & const Size(20, 1));

    expect(await above(OsmlTokens.light), {const Color(0xFFFFFFFF)});
    expect(await above(OsmlTokens.dark), isNot({const Color(0xFF09090B)}));
  });
}

void _imageTests() {
  testWidgets('a print that is moved over the page is not drawn anew, another '
      'one is, and without one nothing is there or kept', (tester) async {
    useScreen(tester, size: const Size(140, 140));
    final first = _print(const Rect.fromLTWH(0, 0, 100, 100));
    final second = _print(const Rect.fromLTWH(0, 0, 100, 50));
    final print = ValueNotifier<ui.Image?>(null);
    addTearDown(print.dispose);
    final images = ImageLedger();

    Widget at(double top) => PrintStage(
      children: [
        Positioned(
          left: 20,
          top: top,
          width: 100,
          height: 100,
          child: PastedPrint(print: print),
        ),
      ],
    );
    await tester.pumpWidget(at(20));
    expect(images.made, 0);

    print.value = first;
    await tester.pump();
    final forOne = images.made;
    expect(forOne, greaterThan(0));
    for (var top = 19.0; top > 0; top--) {
      await tester.pumpWidget(at(top));
    }
    expect(images.made, forOne);

    print.value = second;
    await tester.pump();
    expect(images.made, 2 * forOne);
    expect(images.live, hasLength(forOne));

    print.value = null;
    await tester.pump();
    expect(images.live, isEmpty);
    expect(
      (await stagePixels(
        tester,
      )).coloursIn(const Rect.fromLTWH(0, 0, 140, 140)),
      {OsmlTokens.dark.color(.background)},
    );
  });

  testWidgets('given another print to follow, it draws that one as it changes '
      'and leaves the first', (tester) async {
    final image = _print(const Rect.fromLTWH(0, 0, 100, 100));
    final first = _FollowedPrint(image);
    final second = _FollowedPrint(null);
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    bool isPrinted(PaintedPixels pixels) =>
        pixels.pixelsIn(_cover).any((pixel) => isBlue(pixel.color));

    expect(isPrinted(await _pixelsOf(tester, first)), isTrue);
    expect(first.isFollowed, isTrue);
    expect(isPrinted(await _pixelsOf(tester, second)), isFalse);
    expect(first.isFollowed, isFalse);

    second.value = image;
    await tester.pump();
    expect(isPrinted(await stagePixels(tester)), isTrue);
    first.value = null;
    await tester.pump();
    expect(isPrinted(await stagePixels(tester)), isTrue);

    await tester.pumpWidget(const SizedBox());
    expect(second.isFollowed, isFalse);
  });
}
