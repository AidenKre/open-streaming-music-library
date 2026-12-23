import 'dart:math';

import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'press.dart';
import 'printed_box.dart';

/// Two halftone plates printed under the cover [child]: one in the second
/// plate ink to the lower left, one in the first to the lower right.
///
/// The cover is laid out and pressed as without them. They reach past it by
/// about an eleventh of its width, are not clipped, and take no room and no
/// press.
///
/// Each plate is printed once into an image, or into a few of them, at most
/// eight, for one that moves; a [phase] picks and moves these and prints
/// nothing anew. Equal plates share the images, and these are disposed when
/// the last plate goes or changes.
class CoverPlates extends StatelessWidget {
  const CoverPlates({
    super.key,
    this.seed = 0,
    this.phase,
    required this.child,
  });

  /// Another seed prints other characters.
  final int seed;

  /// The place in the loop, from 0 to 1, where 1 looks as 0 does: bands of
  /// heavier type run outward from the cover, and the plates slide a few
  /// pixels. A loop is drawn for 10 seconds and holds five bands. Null for
  /// plates that stand still, without bands.
  final double? phase;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final mauve = context.osml.color(.secondInkPlate);
    final blue = context.osml.color(.firstInkPlate);
    final blend = overprintOn(context.osml.color(.background));
    return PrintedBox(
      look: (CoverPlates, seed, mauve, blue, blend, phase == null),
      phase: phase,
      plates: (size) => [
        _plate(
          size,
          blend: blend,
          ink: (color: mauve, degrees: 75, seed: 10 * seed + 4),
          reach: Offset(-0.076 * size.width - 3, 0.0876 * size.width + 4),
          tone: (u, v) => 0.25 + 0.7 * (1 - u) * (0.4 + 0.6 * v),
          angleAhead: 2.4,
          bandsAhead: 0.5,
        ),
        _plate(
          size,
          blend: blend,
          ink: (color: blue, degrees: 15, seed: 10 * seed + 3),
          reach: Offset(0.0876 * size.width + 4, 0.0643 * size.width + 3),
          tone: (u, v) => 0.25 + 0.7 * u * (0.35 + 0.65 * (1 - v)),
          angleAhead: 0,
          bandsAhead: 0,
        ),
      ],
      child: child,
    );
  }

  /// A plate of the size of the cover, moved by [reach]. The angle and the
  /// bands of a plate that moves are ahead of the phase.
  Plate _plate(
    Size size, {
    required BlendMode blend,
    required ({Color color, double degrees, int seed}) ink,
    required Offset reach,
    required double Function(double u, double v) tone,
    required double angleAhead,
    required double bandsAhead,
  }) {
    final small = size.width < 200;
    final halftone = Halftone(
      color: ink.color,
      degrees: ink.degrees,
      cell: small ? const Size(6.2, 8.4) : const Size(7.2, 9.6),
      size: small ? 10 : 11.5,
      seed: ink.seed,
    );
    final cover = Offset.zero & size;
    // Clear of the sides, as a cover may lie a little crooked.
    final hidden = cover.deflate(10 + 0.03 * size.width).shift(-reach);
    final phase = this.phase;
    final frame = phase == null
        ? 0
        : (phase * _bands * _framesOfBand).round() % _framesOfBand;

    double banded(double u, double v) {
      final fromMiddle = size.bottomRight(reach) - size.center(Offset.zero);
      final at =
          fromMiddle - Offset(size.width * (1 - u), size.height * (1 - v));
      final outward = max(at.dx.abs(), at.dy.abs()) / (size.width / 2);
      final turns = 3.2 * outward - frame / _framesOfBand - bandsAhead;
      return (tone(u, v) * (0.74 + 0.4 * sin(2 * pi * turns))).clamp(0, 1);
    }

    return Plate(
      area: cover.inflate(12),
      shift:
          reach +
          (phase == null ? Offset.zero : _slide(size, phase, angleAhead)),
      frame: frame,
      blend: blend,
      draw: (press) => printBled(
        press,
        strength: 0.85,
        blend: blend,
        draw: (press) => halftone.print(
          press,
          cover,
          tone: phase == null ? tone : banded,
          hidden: hidden,
        ),
      ),
    );
  }
}

/// How many bands run outward in one loop, and in how many steps each.
const _bands = 5;
const _framesOfBand = 8;

/// Where a plate stands on its way round an ellipse, [ahead] of the phase by an
/// angle.
Offset _slide(Size size, double phase, double ahead) {
  final angle = 2 * pi * (phase % 1) + ahead;
  return Offset(0.0123 * cos(angle), 0.0093 * sin(angle)) * size.width;
}
