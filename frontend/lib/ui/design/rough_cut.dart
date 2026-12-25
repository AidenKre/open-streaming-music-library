import 'dart:math' as math;
import 'dart:ui';

import 'noise.dart';

// The measures here are from the approved drawing: see tokens.dart.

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
  final torn = [tornTop, null, tornBottom, null];
  return Path()..addPolygon([
    for (final (side, from) in corners.indexed)
      ..._edge(
        from,
        corners[(side + 1) % 4],
        side,
        seed,
        reach: torn[side] ?? amplitude,
        toothGap: torn[side] == null ? _cutTooth : _tornTooth,
      ),
  ], true);
}

/// About how far one tooth of an edge is from the next: a torn one has more.
const _cutTooth = 10.0;
const _tornTooth = 6.0;

Iterable<Offset> _edge(
  Offset from,
  Offset to,
  int side,
  int seed, {
  required double reach,
  required double toothGap,
}) sync* {
  final along = to - from;
  final across = Offset(-along.dy, along.dx) / along.distance;
  final points = math.max(1, (along.distance / toothGap).round());
  for (var i = 0; i < points; i++) {
    final off = (noiseAt(i, side, seed) - 0.5) * 2 * reach;
    yield from + along * (i / points) + across * off;
  }
}
