import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'ink_marks.dart';

/// The outline of a piece of [paper] cut by hand: its edges wander up to
/// [wander] pixels off the line. The top and the bottom one are torn instead
/// where [tornTop] and [tornBottom] say how far.
Path cutPaper(
  Rect paper, {
  required int seed,
  required double wander,
  double? tornTop,
  double? tornBottom,
}) {
  final corners = [
    paper.topLeft,
    paper.topRight,
    paper.bottomRight,
    paper.bottomLeft,
  ];
  final reaches = [tornTop ?? wander, wander, tornBottom ?? wander, wander];
  return Path()..addPolygon([
    for (final (side, from) in corners.indexed)
      ..._edge(from, corners[(side + 1) % 4], side, seed, reaches[side]),
  ], true);
}

Iterable<Offset> _edge(
  Offset from,
  Offset to,
  int side,
  int seed,
  double reach,
) sync* {
  final along = to - from;
  final across = Offset(-along.dy, along.dx) / along.distance;
  // An edge that is torn far off the line has more teeth.
  final points = math.max(1, (along.distance / (reach > 2 ? 6 : 10)).round());
  for (var i = 0; i < points; i++) {
    final off = (noise(i, side, seed) - 0.5) * 2 * reach;
    yield from + along * (i / points) + across * off;
  }
}
