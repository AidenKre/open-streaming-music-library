import 'dart:math';

import 'package:flutter/widgets.dart';

import 'noise.dart';
import 'osml_theme.dart';
import 'press.dart';
import 'printed_box.dart';

/// The characters a [Smudge] is typed in, by the way their strokes lie.
enum SmudgeStrokes { level, slanted }

/// The smudges of the app, each with blobs of its own.
enum SmudgeShape {
  emptyPage,
  emptyPageWide,
  besideEmptyPage,
  errorPageTop,
  errorPageFoot,
}

/// A faint patch of worn print in the colour of the text, for a page that has
/// little on it.
///
/// It fills a square in the middle of the box it is given, as wide as the
/// shorter side: blobs of heavy type round the middle, and stray thin strokes
/// up to the corners. It takes no press, and a screen reader skips it.
///
/// It is printed once into an image, or into a few of them, at most eight, for
/// one that shimmers; a [phase] picks one and prints nothing anew. Equal
/// smudges share the images, and these are disposed when the last smudge goes
/// or changes.
class Smudge extends StatelessWidget {
  const Smudge({
    super.key,
    this.shape = .emptyPage,
    this.strokes = .level,
    this.place,
    this.seed = 0,
    this.phase,
  });

  final SmudgeShape shape;

  final SmudgeStrokes strokes;

  /// Where the middle of the patch lies in the noise that shapes it, in logical
  /// pixels: another place gives other blobs. Null for a place that goes with
  /// the [strokes].
  final Offset? place;

  /// Another seed gives the patch another shape.
  final int seed;

  /// The place in the loop, from 0 to 1, where 1 looks as 0 does: a wave runs
  /// over the characters. A loop is drawn for 8 seconds and holds two waves. A
  /// smudge that shimmers is a little stronger than one that stands still, for
  /// which this is null.
  final double? phase;

  @override
  Widget build(BuildContext context) {
    final ink = context.osml.color(.text);
    return PrintedBox(
      look: (Smudge, strokes, place, seed, ink, phase == null),
      phase: phase,
      plates: (size) => [_plate(size, ink)],
    );
  }

  Plate _plate(Size size, Color ink) {
    final middle = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    final patch = Rect.fromCircle(center: middle, radius: radius);
    final phase = this.phase;
    final frame = frameAt(phase, turns: _waves);
    final (ownPlace, pattern, characters) = switch (strokes) {
      .level => (const Offset(300, 640), 53 + seed, ToneCharacters.level),
      .slanted => (const Offset(1000, 250), 52 + seed, ToneCharacters.slanted),
    };

    double tone(Offset at) {
      final from = at - middle;
      if (from.distance > radius) return 0;
      final spot = (place ?? ownPlace) + from;
      final worn =
          smoothNoiseAt(spot.dx / 26, spot.dy / 20, pattern) -
          0.4 -
          0.45 * from.distance / radius;
      if (worn <= 0) return 0;
      if (phase == null) return 2.2 * worn;
      final wave = 2 * pi * frame + from.dx / 11 + from.dy / 8;
      return 2.2 * worn * (0.62 + 0.38 * sin(wave));
    }

    return Plate(
      area: patch.inflate(6),
      frame: frame,
      draw: (press) => press.layer(
        strength: phase == null ? 0.2 : 0.3,
        draw: () => press.field(
          patch,
          tone: tone,
          characters: characters,
          color: ink,
          seed: pattern + 10,
          grain: 0.1,
        ),
      ),
    );
  }
}

/// How many waves run over a smudge in one loop.
const _waves = 2;
