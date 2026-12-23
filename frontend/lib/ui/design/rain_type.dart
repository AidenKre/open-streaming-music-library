import 'dart:math' as math;
import 'dart:ui';

import 'rainfall.dart';

/// How long the rain falls before it begins again, on its own clock, which goes
/// at half speed.
const rainLoop = Duration(seconds: 10);

/// The seconds since the loop began, on the clock of the rain, after it has
/// fallen for [time].
double rainSecondsAt(Duration time) =>
    time.inMicroseconds /
    2 %
    rainLoop.inMicroseconds /
    Duration.microsecondsPerSecond;

/// The size of the cells that the characters of the rain are typed in.
const rainCell = Size(9, 16);

/// The middle of the column of cells that [x] is in.
double rainColumnAt(double x) =>
    ((x / rainCell.width).floor() + 0.5) * rainCell.width;

/// How much ink a mark struck with [strength], from 0 to 1, leaves: never so
/// little that it is lost on the ground of the page.
double rainInkOf(double strength, {required bool isFirstInk}) =>
    math.max(strength, isFirstInk ? 0.8 : 0.9);

/// [top] struck twice: first the print in the other ink, [paler] and
/// [outOfRegister] by so much, and [top] over it.
List<RainMark> strikeTwice(
  RainMark top, {
  Offset outOfRegister = const Offset(3, 3),
  double paler = 0.62,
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
      opacity: _inSteps(opacity * paler),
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

/// Twenty shades of an ink, so that few characters have to be laid out.
double _inSteps(double opacity) => (opacity * 20).round() / 20;
