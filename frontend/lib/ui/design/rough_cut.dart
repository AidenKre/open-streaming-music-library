import 'dart:math' as math;
import 'dart:ui';

import 'noise.dart';

/// The outline of [strip] as if cut by hand: its edges wander up to
/// [amplitude] pixels off the line, for the same [seed] always alike. The top
/// and the bottom one are torn instead where [tornTop] and [tornBottom] say how
/// far.
Path cutRoughly(
  Rect strip, {
  required int seed,
  required double amplitude,
  double? tornTop,
  double? tornBottom,
}) {
  if (strip.isEmpty) return Path();
  final corners = [
    strip.topLeft,
    strip.topRight,
    strip.bottomRight,
    strip.bottomLeft,
  ];
  final reaches = [
    tornTop ?? amplitude,
    amplitude,
    tornBottom ?? amplitude,
    amplitude,
  ];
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
    final off = (noiseAt(i, side, seed) - 0.5) * 2 * reach;
    yield from + along * (i / points) + across * off;
  }
}
