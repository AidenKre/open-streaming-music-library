import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/features/player/view/visualizer_landscape.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// How large the landscape is drawn.
enum LandscapeSize {
  compact(
    lines: 16,
    tallest: 28,
    depth: 34,
    column: 4.6,
    frontType: 8.5,
    backType: 5,
    plate: Offset(-2.5, 2),
    plateStrength: 0.7,
  ),
  wide(
    lines: 30,
    tallest: 58,
    depth: 86,
    column: 5.2,
    frontType: 10,
    backType: 5.5,
    plate: Offset(-3.5, 2.5),
    plateStrength: 0.9,
  );

  const LandscapeSize({
    required this.lines,
    required this.tallest,
    required this.depth,
    required this.column,
    required this.frontType,
    required this.backType,
    required this.plate,
    required this.plateStrength,
  });

  final int lines;

  /// The height of the highest peak of the front line.
  final double tallest;

  /// How far above the front line the farthest one stands.
  final double depth;

  /// The width of one mark's place in the front line.
  final double column;
  final double frontType;
  final double backType;

  /// Where the second print of the front line stands, and how strong it is.
  final Offset plate;
  final double plateStrength;
}

/// How small the farthest line is beside the front one.
const _farthest = 0.45;

/// How much closer together the far lines are than the near ones.
const _crowding = 0.7;

/// One cut of the landscape as it stands in perspective.
class LandscapeLine {
  LandscapeLine(LandscapeCut cut, LandscapeSize size, Size area)
    : step = cut.step,
      isFront = cut.isFront,
      values = cut.heights,
      scale = 1 / (1 + (1 / _farthest - 1) * cut.age / size.lines) {
    final back = cut.age / size.lines;
    base =
        area.height -
        1 -
        size.depth * (1 + _crowding) * back / (1 + _crowding * back);
    nearness = ((scale - _farthest) / (1 - _farthest)).clamp(0.0, 1.0);
    final pointSize =
        size.backType +
        (size.frontType - size.backType) * nearness +
        (isFront ? 1 : 0);
    typeSize = (pointSize * 2).round() / 2;
    height = [for (final value in values) size.tallest * scale * value];
    final middle = area.width / 2;
    x = [
      for (var j = 0; j < values.length; j++)
        middle + ((j + 0.5) * size.column - middle) * scale,
    ];
    // A line fades in as it comes over the horizon.
    final arrived = ((size.lines - cut.age) / 3).clamp(0.0, 1.0);
    final shade = (nearness * 4).round() / 4;
    double faded(double ink) => (ink * (0.4 + 0.6 * arrived) * 8).ceil() / 8;
    strength = faded(0.3 + 0.7 * shade);
    threadStrength = faded(0.45 + 0.55 * shade);
    stride = math.max(1, (0.6 * typeSize / (size.column * scale)).round());
  }

  final int step;
  final bool isFront;
  final List<double> values;

  /// 1 at the front, smaller farther back.
  final double scale;

  /// From 0 at the back to 1 at the front.
  late final double nearness;
  late final double base;
  late final double typeSize;
  late final List<double> height;
  late final List<double> x;

  /// How strong its ink is.
  late final double strength;

  /// How strong the ink of the threads that end on it is.
  late final double threadStrength;

  /// Only every one of so many columns is typed.
  late final int stride;

  /// The tops that stand clear of the ground at both sides.
  late final List<int> crests = [
    for (var j = 5; j < values.length - 5; j++)
      if (values[j] > 0.17 &&
          values[j] > values[j - 1] &&
          values[j] >= values[j + 1] &&
          values[j] - values[j - 5] > 0.02 &&
          values[j] - values[j + 5] > 0.02)
        j,
  ];

  Offset topOf(int column) =>
      Offset(x[column], base - height[column] - 1.5 * scale);
}
