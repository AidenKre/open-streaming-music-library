import 'dart:math';

import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'press.dart';
import 'printed_box.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// Decoration for bare ground, such as beside a title: a halftone in both
/// plate inks, out of register, that thins out from its middle.
///
/// It fills the box it is given. The two prints stand and move a few pixels
/// past it, not clipped. It takes no press, and a screen reader skips it.
///
/// Each ink is printed once into an image, which a [phase] only moves. Equal
/// patches share the images, and these are disposed when the last patch goes
/// or changes.
class TonerPatch extends StatelessWidget {
  /// A round patch that ends at the sides of the box.
  const TonerPatch({
    super.key,
    this.seed = 0,
    this.slide = const Size(10, 7),
    this.phase,
  }) : corner = null,
       hangsOverTop = false;

  /// A round patch that a page shows over its top and not beside a title.
  const TonerPatch.overTop({
    super.key,
    this.seed = 0,
    this.slide = const Size(10, 7),
    this.phase,
  }) : corner = null,
       hangsOverTop = true;

  /// The quarter of a patch, fullest in [corner] of the box. In a box narrower
  /// than 100 pixels the type is smaller and reaches a little further.
  const TonerPatch.corner(
    Alignment this.corner, {
    super.key,
    this.seed = 0,
    this.slide = const Size(10, 7),
    this.phase,
  }) : hangsOverTop = false;

  /// Whether a page places it over its top.
  final bool hangsOverTop;

  /// The corner a quarter patch thins out from; null for a round one.
  final Alignment? corner;

  /// Another seed prints other characters.
  final int seed;

  /// How far each print moves to either side, and up and down, from its middle.
  final Size slide;

  /// The place in the loop in which the two prints slide over each other, from
  /// 0 to 1, where 1 looks as 0 does. A loop is drawn for 10 seconds. Null, for
  /// a patch that stands still, looks as 0 does.
  final double? phase;

  @override
  Widget build(BuildContext context) {
    final secondPlateInk = context.osml.color(PlateInk.second.color);
    final firstPlateInk = context.osml.color(PlateInk.first.color);
    final blend = overprintOn(context.osml.color(.background));
    return PrintedBox(
      look: (
        TonerPatch,
        corner,
        seed,
        slide,
        secondPlateInk,
        firstPlateInk,
        blend,
      ),
      phase: phase,
      plates: (size) => [
        _plate(
          size,
          blend: blend,
          shift:
              (corner == null ? const Offset(2, 8) : const Offset(7, 12)) +
              _moved(2.4),
          ink: (plate: .second, color: secondPlateInk, seed: 10 * seed + 2),
        ),
        _plate(
          size,
          blend: blend,
          shift: PlateInk.firstRegister + _moved(0),
          ink: (plate: .first, color: firstPlateInk, seed: 10 * seed + 1),
        ),
      ],
    );
  }

  Offset _moved(double ahead) =>
      slideAt(phase ?? 0, ahead: ahead, radii: slide);

  Plate _plate(
    Size size, {
    required BlendMode blend,
    required Offset shift,
    required ({PlateInk plate, Color color, int seed}) ink,
  }) {
    final corner = this.corner;
    final box = Offset.zero & size;
    final (cell, typeSize, radius) = switch (corner) {
      null => (const Size(7.6, 10), 12.0, 0.5),
      _ when size.width < 100 => (const Size(7.4, 9.6), 11.0, 1.1),
      _ => (const Size(8.4, 11), 13.0, 1.0),
    };
    final halftone = Halftone(
      plate: ink.plate,
      color: ink.color,
      cell: cell,
      size: typeSize,
      seed: ink.seed,
    );
    final middle = (corner ?? Alignment.center).alongSize(const Size.square(1));
    final tone = _bloom(middle, radius);
    return Plate(
      area: box.inflate(12),
      shift: shift,
      blend: blend,
      draw: (press) => press.bledLayer(
        strength: corner == null ? 0.75 : 0.8,
        blend: blend,
        draw: () => halftone.print(press, box, tone: tone),
      ),
    );
  }
}

/// The tone of a patch that is fullest in [middle], at 0.94, thins out to 0.22
/// and ends [radius] from it.
double Function(double u, double v) _bloom(Offset middle, double radius) =>
    (u, v) {
      final outward = (Offset(u, v) - middle).distance / radius;
      return outward >= 1 ? 0 : 0.22 + 0.72 * pow(1 - outward, 1.2);
    };
