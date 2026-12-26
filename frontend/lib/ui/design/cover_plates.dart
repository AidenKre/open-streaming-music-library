import 'dart:math';

import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'press.dart';
import 'printed_box.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// Two halftone plates printed under the cover [child]: one in the second
/// plate ink to the lower left, one in the first to the lower right.
///
/// The cover is laid out and pressed as without them. They stand out from it by
/// their [reach], are not clipped, and take no room and no press. They go on a
/// little way under its sides, so what stands in for a cover and is see-through
/// needs a ground of its own where [areUnder] says so.
///
/// Each plate is printed once into an image, or into a few of them, at most
/// eight, for one that moves; a [phase] picks and moves these and prints
/// nothing anew. Equal plates share the images, and these are disposed when
/// the last plate goes or changes.
class CoverPlates extends StatelessWidget {
  const CoverPlates({
    super.key,
    this.seed = 0,
    this.reach,
    this.phase,
    required this.child,
  });

  /// Another seed prints other characters.
  final int seed;

  /// How far the plates stand out from the cover. At 1 it is 26 pixels to the
  /// left and 30 down for the second plate ink, and 30 to the right and 22 down
  /// for the first, and a few pixels more at any reach. Null for a reach that
  /// grows with the cover and is 1 at a width of about 340.
  final double? reach;

  /// The place in the loop, from 0 to 1, where 1 looks as 0 does: bands of
  /// heavier type run outward from the cover, and the plates slide a few pixels
  /// and swell on each of the 20 beats of the loop. It holds five bands and is
  /// drawn to take the time [loop]. Null for plates that stand still, without
  /// bands or beats.
  final double? phase;

  final Widget child;

  static const loop = Duration(seconds: 10);

  /// Whether [context] is in a cover on plates.
  static bool areUnder(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_OnPlates>() != null;

  @override
  Widget build(BuildContext context) {
    final secondPlateInk = context.osml.color(PlateInk.second.color);
    final firstPlateInk = context.osml.color(PlateInk.first.color);
    final blend = overprintOn(context.osml.color(.background));
    return PrintedBox(
      look: (
        CoverPlates,
        seed,
        secondPlateInk,
        firstPlateInk,
        blend,
        reach,
        phase == null,
      ),
      phase: phase,
      plates: (size) => [
        _plate(
          size,
          blend: blend,
          ink: (
            plate: .second,
            color: secondPlateInk,
            seed: 10 * seed + 4,
            register: const Offset(-3, 4),
          ),
          outward: const Offset(-26, 30),
          // Heaviest at the lower left corner, from 0.95 down to 0.25.
          tone: (u, v) => 0.25 + 0.7 * (1 - u) * (0.4 + 0.6 * v),
          angleAhead: 2.4,
          bandsAhead: 0.5,
        ),
        _plate(
          size,
          blend: blend,
          ink: (
            plate: .first,
            color: firstPlateInk,
            seed: 10 * seed + 3,
            register: PlateInk.firstRegister,
          ),
          outward: const Offset(30, 22),
          // Heaviest at the upper right corner.
          tone: (u, v) => 0.25 + 0.7 * u * (0.35 + 0.65 * (1 - v)),
          angleAhead: 0,
          bandsAhead: 0,
        ),
      ],
      child: _OnPlates(child: child),
    );
  }

  /// The width below which a cover gets the smaller characters.
  static const _smallCover = 200.0;

  /// How much the reach grows with each pixel of the width of the cover.
  static const _reachPerPixel = 0.00292;

  /// A plate of the size of the cover, moved [outward] as far as the reach says
  /// and by the register of its [ink]. The angle and the bands of a plate that
  /// moves are ahead of the phase.
  Plate _plate(
    Size size, {
    required BlendMode blend,
    required ({PlateInk plate, Color color, int seed, Offset register}) ink,
    required Offset outward,
    required double Function(double u, double v) tone,
    required double angleAhead,
    required double bandsAhead,
  }) {
    final small = size.width < _smallCover;
    final halftone = Halftone(
      plate: ink.plate,
      color: ink.color,
      cell: small ? const Size(6.2, 8.4) : const Size(7.2, 9.6),
      size: small ? 10 : 11.5,
      seed: ink.seed,
    );
    final cover = Offset.zero & size;
    final reach = this.reach ?? size.width * _reachPerPixel;
    final fromCover = outward * reach + ink.register;
    // Clear of the sides, as a cover may lie a little crooked.
    final hidden = cover.deflate(10 + 0.03 * size.width).shift(-fromCover);
    final phase = this.phase;
    final frame = frameAt(phase, turns: _bands);

    // A wave outward from the middle of the cover swings the tone between 0.34
    // and 1.14 of itself. Four beats on each band add a tenth and fade away
    // before the next one.
    double banded(double u, double v) {
      final fromMiddle =
          fromCover + Offset((u - 0.5) * size.width, (v - 0.5) * size.height);
      final distance =
          max(fromMiddle.dx.abs(), fromMiddle.dy.abs()) / (size.width / 2);
      final turns = 3.2 * distance - frame - bandsAhead;
      final beat = exp(-(4 * frame % 1) * 0.5 / 0.13);
      return (tone(u, v) * (0.74 + 0.4 * sin(2 * pi * turns)) + 0.1 * beat)
          .clamp(0, 1);
    }

    return Plate(
      area: cover.inflate(12),
      shift:
          fromCover +
          (phase == null
              ? Offset.zero
              : slideAt(
                  phase,
                  ahead: angleAhead,
                  radii: const Size(4.2, 3.2) * reach,
                )),
      frame: frame,
      blend: blend,
      draw: (press) => press.bledLayer(
        strength: 0.85,
        blend: blend,
        draw: () => halftone.print(
          press,
          cover,
          tone: phase == null ? tone : banded,
          hidden: hidden,
        ),
      ),
    );
  }
}

class _OnPlates extends InheritedWidget {
  const _OnPlates({required super.child});

  @override
  bool updateShouldNotify(_OnPlates old) => false;
}

/// How many bands run outward in one loop.
const _bands = 5;
