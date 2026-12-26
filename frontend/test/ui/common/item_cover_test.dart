import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover.dart' show CoverShape;
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/tape.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/painted_pixels.dart';
import '../design/print_piece.dart' show InkTest, blueInk, linesOf, plainInks;

const _screenKey = ValueKey('screen');
const _pictureKey = ValueKey('picture');

/// Where the cover stands on the screen.
const _corner = Offset(60, 60);

final _cover = find.byType(ItemCover);

/// Shows a cover of [size] pixels on the ground of [tokens]. Its picture is of
/// the one colour [picture], or not painted at all.
Future<void> _show(
  WidgetTester tester, {
  required double size,
  CoverShape shape = .square,
  bool isPlaying = false,
  OsmlColor? tapeInk = .borderStrong,
  int seed = 0,
  Color? picture,
  OsmlTokens tokens = OsmlTokens.dark,
}) async {
  tester.view.physicalSize = const Size(400, 400) * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    osmlApp(
      tokens,
      RepaintBoundary(
        key: _screenKey,
        child: ColoredBox(
          color: tokens.color(.background),
          child: Stack(
            children: [
              Positioned(
                left: _corner.dx,
                top: _corner.dy,
                width: size,
                height: size,
                child: ItemCover(
                  shape: shape,
                  isPlaying: isPlaying,
                  tapeInk: tapeInk,
                  seed: seed,
                  child: SizedBox.expand(
                    key: _pictureKey,
                    child: picture == null ? null : ColoredBox(color: picture),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

Future<PaintedPixels> _painted(WidgetTester tester) =>
    PaintedPixels.of(tester, find.byKey(_screenKey));

/// How far the picture is turned, in degrees.
double _turnOf(WidgetTester tester) {
  final picture = tester.renderObject(find.byKey(_pictureKey));
  final transform = picture.getTransformTo(null);
  return math.atan2(transform.entry(1, 0), transform.entry(0, 0)) *
      180 /
      math.pi;
}

void main() {
  setUpAll(loadAppFonts);

  _turnTests();
  _inkTests();
  _tapeInkTests();
  _untapedTests();
  _cropMarkTests();
  _labelPlaceTests();
  _labelColourTests();
}

void _turnTests() {
  testWidgets('an album cover fills its place and is turned by less than two '
      'degrees, each in its own way, and the picture of an artist stands '
      'upright', (tester) async {
    final turns = <double>{};
    for (var seed = 0; seed < 8; seed++) {
      await _show(tester, size: 40, seed: seed);
      expect(tester.getSize(_cover), const Size.square(40));
      expect(tester.getSize(find.byKey(_pictureKey)), const Size.square(40));
      expect(_turnOf(tester).abs(), lessThan(2), reason: 'seed $seed');
      turns.add(_turnOf(tester));

      await _show(tester, size: 40, seed: seed, shape: .round);
      expect(tester.getSize(find.byKey(_pictureKey)), const Size.square(40));
      expect(_turnOf(tester), 0, reason: 'seed $seed');
    }
    expect(turns.length, greaterThan(4));
  });
}

void _inkTests() {
  for (final shape in CoverShape.values) {
    for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
      final holder = shape == .square ? 'tape' : 'ring';
      testWidgets('the $holder of a cover is blue only while the item is '
          'playing, $theme', (tester) async {
        // How much more blue than red the bluest pixel is. The first ink has
        // over 0.3 of it, the ink of a tape at rest at most 0.12.
        Future<double> bluest({required bool isPlaying}) async {
          await _show(
            tester,
            size: 40,
            shape: shape,
            isPlaying: isPlaying,
            tokens: tokens,
          );
          final pixels = await _painted(tester);
          final around = tester.getRect(_cover).inflate(14);
          expect(
            pixels.inkOn(tokens.color(.background), around),
            greaterThan(0.002),
            reason: 'something holds it',
          );
          return pixels
              .pixelsIn(around)
              .map((pixel) => pixel.color.b - pixel.color.r)
              .reduce(math.max);
        }

        expect(await bluest(isPlaying: false), lessThan(0.15));
        expect(await bluest(isPlaying: true), greaterThan(0.18));
      });
    }
  }
}

void _tapeInkTests() {
  testWidgets('a cover is held by tape in the ink it is given, and in the '
      'first ink while the item is playing', (tester) async {
    Future<bool> has(InkTest ink) async {
      final pixels = await _painted(tester);
      return pixels.pixelsIn(tester.getRect(_cover).inflate(14)).any((pixel) {
        final Color(:r, :g, :b) = pixel.color;
        return ink((r * 255).round(), (g * 255).round(), (b * 255).round());
      });
    }

    bool redInk(int red, int green, int blue) =>
        red > 60 && green < red / 2 && blue < red / 2;

    for (final (isPlaying, seesGiven, seesFirst) in [
      (false, true, false),
      (true, false, true),
    ]) {
      await _show(
        tester,
        size: 200,
        isPlaying: isPlaying,
        tapeInk: .secondInk,
        tokens: plainInks,
      );
      expect(await has(redInk), seesGiven, reason: 'playing: $isPlaying');
      expect(await has(blueInk), seesFirst, reason: 'playing: $isPlaying');
    }
  });
}

void _untapedTests() {
  testWidgets('a cover without an ink for its tape has none, also while the '
      'item is playing, and is turned as with it', (tester) async {
    for (final size in [56.0, 200.0]) {
      await _show(tester, size: size, seed: 3);
      expect(find.byType(Tape), findsOneWidget);
      final turn = _turnOf(tester);
      for (final isPlaying in [false, true]) {
        await _show(
          tester,
          size: size,
          seed: 3,
          isPlaying: isPlaying,
          tapeInk: null,
        );
        expect(find.byType(Tape), findsNothing);
        expect(_turnOf(tester), closeTo(turn, 0.001));
      }
    }
  });
}

void _cropMarkTests() {
  testWidgets('an album cover has crop marks outside all its corners from 60 '
      'pixels on', (tester) async {
    for (final (size, hasMarks) in [(59.0, false), (60.0, true)]) {
      await _show(tester, size: size);
      final pixels = await _painted(tester);
      final Rect(:left, :top, :right, :bottom) = tester.getRect(_cover);
      for (final (index, mark) in [
        Offset(left - 12, top - 3),
        Offset(right + 12, top - 3),
        Offset(left - 12, bottom + 3),
        Offset(right + 12, bottom + 3),
      ].indexed) {
        expect(
          pixels.inkOn(
            OsmlTokens.dark.color(.background),
            Rect.fromCenter(center: mark, width: 10, height: 10),
          ),
          hasMarks ? greaterThan(0.005) : 0,
          reason: 'corner $index at $size pixels',
        );
      }
    }
  });
}

void _labelPlaceTests() {
  testWidgets('the label "Playing" lies at the left edge of the album cover, '
      'near the top under 130 pixels and near the bottom from there on', (
    tester,
  ) async {
    for (final (size, middle) in [
      (90.0, const Offset(32, 17)),
      (129.0, const Offset(32, 17)),
      (130.0, const Offset(32, 120)),
      (206.0, const Offset(32, 196)),
    ]) {
      await _show(tester, size: size, isPlaying: true);
      final label = linesOf(tester, _cover).single;
      expect(label.text, 'PLAYING');
      expect(
        label.rect.center,
        offsetMoreOrLessEquals(middle, epsilon: 4),
        reason: 'at $size pixels',
      );
    }
  });

  testWidgets('a smaller album cover, one that is not playing and the picture '
      'of an artist have no label', (tester) async {
    for (final (size, shape, isPlaying) in [
      (89.0, CoverShape.square, true),
      (206.0, CoverShape.square, false),
      (206.0, CoverShape.round, true),
    ]) {
      await _show(tester, size: size, shape: shape, isPlaying: isPlaying);
      expect(linesOf(tester, _cover), isEmpty, reason: '$size, $shape');
    }
  });
}

void _labelColourTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('the label "Playing" is dark letters on pale paper, $theme', (
      tester,
    ) async {
      await _show(
        tester,
        size: 206,
        isPlaying: true,
        picture: const Color(0xFF603030),
        tokens: tokens,
      );
      final pixels = await _painted(tester);
      final label = linesOf(tester, _cover).single.rect.shift(_corner);

      double shareOf(OsmlColor ink) {
        final colours = pixels.pixelsIn(
          Rect.fromCenter(center: label.center, width: 50, height: 10),
        );
        final like = colours.where(
          (pixel) =>
              colourDistance(pixel.color, OsmlTokens.dark.color(ink)) < 0.25,
        );
        return like.length / colours.length;
      }

      expect(shareOf(.text), greaterThan(0.4));
      expect(shareOf(.textInverse), greaterThan(0.03));
    });
  }
}
