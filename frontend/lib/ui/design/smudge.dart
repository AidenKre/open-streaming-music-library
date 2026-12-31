import 'dart:math';

import 'package:flutter/widgets.dart';

import 'noise.dart';
import 'osml_theme.dart';
import 'press.dart';
import 'printed_box.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The smudges of the app, each with blobs of its own, by where they lie.
enum SmudgeShape {
  /// On an empty page on compact.
  emptyPage(.level, Offset(300, 640), seed: 53),

  /// At the foot of an empty page on wide.
  emptyPageWide(.level, Offset(300, 600), seed: 53),

  /// Beside the words of an empty page on wide.
  besideEmptyPage(.slanted, Offset(1000, 250), seed: 52),

  /// At the top of a page that failed.
  errorPageTop(.slanted, Offset(200, 240), seed: 52),

  /// At the foot of a page that failed.
  errorPageFoot(.level, Offset(1040, 560), seed: 51),

  /// The patch at the top of the pages before the app is open.
  signInTop(.slanted, Offset(60, 150), seed: 52),

  /// The patch at the foot of those pages.
  signInFoot(.level, Offset(330, 760), seed: 53);

  const SmudgeShape(this._characters, this._middle, {required int seed})
    : _seed = seed;

  final ToneCharacters _characters;

  /// Where the middle of the patch lies in the noise that shapes it.
  final Offset _middle;

  /// Picks that noise.
  final int _seed;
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
  const Smudge({super.key, required this.shape, this.phase});

  final SmudgeShape shape;

  /// The place in the loop, from 0 to 1, where 1 looks as 0 does: a wave runs
  /// over the characters. A loop is drawn for 8 seconds and holds two waves. A
  /// smudge that shimmers is a little stronger than one that stands still, for
  /// which this is null.
  final double? phase;

  @override
  Widget build(BuildContext context) {
    final ink = context.osml.color(.text);
    return PrintedBox(
      look: (Smudge, shape, ink, phase == null),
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
    final SmudgeShape(:_characters, :_seed) = shape;

    // Blobs of about 26 by 20 pixels, where the noise is above 0.4 in the
    // middle and above 0.85 at the rim. The wave of one that shimmers takes a
    // blob down to a quarter of its tone.
    double tone(Offset at) {
      final from = at - middle;
      if (from.distance > radius) return 0;
      final spot = shape._middle + from;
      final worn =
          smoothNoiseAt(spot.dx / 26, spot.dy / 20, _seed) -
          0.4 -
          0.45 * from.distance / radius;
      if (worn <= 0) return 0;
      if (phase == null) return _toneOfWorn * worn;
      final wave = 2 * pi * frame + from.dx / 11 + from.dy / 8;
      return _toneOfWorn * worn * (0.62 + 0.38 * sin(wave));
    }

    return Plate(
      area: patch.inflate(6),
      frame: frame,
      draw: (press) => press.layer(
        strength: phase == null ? 0.2 : 0.3,
        draw: () => press.field(
          patch,
          tone: tone,
          characters: _characters,
          color: ink,
          seed: _seed + 10,
          grain: 0.1,
        ),
      ),
    );
  }
}

/// How many waves run over a smudge in one loop.
const _waves = 2;

/// How fast the tone of a blob grows from its edge.
const _toneOfWorn = 2.2;
