import 'dart:math' as math;
import 'dart:ui';

/// A character struck once: with its middle at [center], measured from the top
/// left corner of the box that is painted, in the type size [size] and turned
/// clockwise by [turn] radians, in the first or the second of the two print
/// inks.
typedef RainMark = ({
  String character,
  Offset center,
  double size,
  double turn,
  FontWeight weight,
  bool isFirstInk,
  double opacity,
});

/// The size of the cells that the characters of the rain are typed in.
const rainCell = Size(9, 16);

/// The least of each print ink, from 0 to 1, that is not lost on the ground it
/// is printed on.
class LeastInk {
  LeastInk.on(Color ground, {required Color firstInk, required Color secondInk})
    : _first = _leastOn(ground, firstInk),
      _second = _leastOn(ground, secondInk);

  final double _first;
  final double _second;

  /// How much ink a mark struck with [strength], from 0 to 1, leaves.
  double orMore(double strength, {required bool isFirstInk}) =>
      math.max(strength, isFirstInk ? _first : _second);

  /// The palest shade of [ink] with a little more than the contrast of 4.5:1
  /// that a text needs.
  static double _leastOn(Color ground, Color ink) {
    final groundLight = ground.computeLuminance() + 0.05;
    for (var shade = 1; shade < _shades; shade++) {
      final light =
          Color.lerp(ground, ink, shade / _shades)!.computeLuminance() + 0.05;
      final contrast =
          math.max(light, groundLight) / math.min(light, groundLight);
      if (contrast >= 4.6) return shade / _shades;
    }
    return 1;
  }
}

/// [top] struck twice: first the print in the other ink, [outOfRegister] by so
/// much and with [inkShare] of the ink of [top], and [top] over it.
List<RainMark> strikeTwice(
  RainMark top, {
  Offset outOfRegister = const Offset(3, 3),
  double inkShare = 0.62,
}) {
  final (:character, :center, :size, :turn, :weight, :isFirstInk, :opacity) =
      top;
  return [
    (
      character: character,
      center: center + outOfRegister,
      size: size,
      turn: turn,
      weight: FontWeight(weight.value - 60),
      isFirstInk: !isFirstInk,
      opacity: _inSteps(opacity * inkShare),
    ),
    (
      character: character,
      center: center,
      size: size,
      turn: turn,
      weight: weight,
      isFirstInk: isFirstInk,
      opacity: _inSteps(opacity),
    ),
  ];
}

/// How many shades an ink has: few, so that few characters have to be laid out.
const _shades = 20;

double _inSteps(double opacity) => (opacity * _shades).round() / _shades;
