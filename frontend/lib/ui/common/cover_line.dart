import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// How many covers, or cards, stand on one line, how wide each is and how far
/// the next one begins after it.
@immutable
class CoverLine {
  const CoverLine({
    required this.count,
    required this.cover,
    required this.step,
  });

  /// As many as fill the [room], each at least [least] wide and the [gap]
  /// apart, but no fewer than [fewest] and no more than [most]. In more room
  /// than covers of [widest] need, they stand further apart.
  factory CoverLine.filling(
    double room, {
    required double least,
    required double gap,
    int fewest = 1,
    int? most,
    double widest = double.infinity,
  }) {
    final fitting = math.max(fewest, (room + gap) ~/ (least + gap));
    final count = most == null ? fitting : math.min(fitting, most);
    // A window may have no width yet.
    final step = math.max(gap, (room + gap) / count);
    return CoverLine(
      count: count,
      cover: math.min(widest, step - gap),
      step: step,
    );
  }

  /// That of a layout that is not wide: two, or as many more as leave each 150
  /// pixels. A cover stands on a card that is [inset] wider at either side, and
  /// two cards side by side do not overlap.
  factory CoverLine.ofCards(double room, {required double inset}) =>
      CoverLine.filling(
        room,
        least: 150,
        gap: math.max(14, 2 * inset),
        fewest: 2,
      );

  /// As many of the width [cover], the [gap] apart, as the [room] has, one at
  /// least.
  factory CoverLine.fixed(
    double room, {
    required double cover,
    required double gap,
  }) => CoverLine(
    count: math.max(1, (room + gap) ~/ (cover + gap)),
    cover: cover,
    step: cover + gap,
  );

  final int count;
  final double cover;
  final double step;
}
