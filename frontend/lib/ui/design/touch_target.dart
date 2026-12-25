import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// The room a finger needs to hit [child]: as large as [child], and at least 48
/// pixels on each side where the parent leaves the room. A smaller [child]
/// stands in its middle at its own size: it gets the constraints of the parent
/// unchanged.
class TouchTarget extends StatelessWidget {
  const TouchTarget({super.key, this.minHeight, required this.child});

  /// The least height where that is not 48.
  final double? minHeight;

  final Widget child;

  static const _leastSide = 48.0;

  /// How wide the room is for a child of [width].
  static double widthFor(double width) => math.max(_leastSide, width);

  @override
  Widget build(BuildContext context) => Stack(
    alignment: Alignment.center,
    fit: StackFit.passthrough,
    children: [
      SizedBox(width: _leastSide, height: minHeight ?? _leastSide),
      child,
    ],
  );
}
