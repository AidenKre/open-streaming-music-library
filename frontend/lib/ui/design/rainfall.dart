import 'dart:ui';

/// A character struck once: with its middle at [center] of the page, in the
/// type size [size] and turned clockwise by [turn] radians, in the first or the
/// second of the two print inks.
typedef RainMark = ({
  String character,
  Offset center,
  double size,
  double turn,
  FontWeight weight,
  bool isFirstInk,
  double opacity,
});

/// Where the rain stands on a page after it has fallen for a time. A page of
/// the same size always has the same rain, and after 20 seconds it begins
/// again without a seam.
///
/// Every character is struck twice, in one ink and, a little off and paler, in
/// the other. The marks are in the order they are struck in.
class Rainfall {
  Rainfall(this.page, {this.edge});

  final Size page;

  /// How far below the top of the page the rain lands, over the whole width.
  /// Without one it falls out at the foot of the page.
  final double? edge;

  /// The marks of each drop in sight. A drop falls down and to the left, and
  /// its characters lean with it. They have at most 20% of their ink, so that a
  /// text stays readable over them.
  List<List<RainMark>> dropsAt(Duration time) => throw UnimplementedError();

  /// The splashes on the [edge] and the line of water along it, at full ink;
  /// none without an edge.
  List<RainMark> waterAt(Duration time) => throw UnimplementedError();
}
