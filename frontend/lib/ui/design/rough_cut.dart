import 'dart:math' as math;
import 'dart:ui';

import 'ink_marks.dart';

/// The outline of [strip] as if cut by hand: its edges wander up to
/// [amplitude] pixels off the line, for the same [seed] always alike.
Path cutRoughly(Rect strip, {required int seed, required double amplitude}) {
  if (strip.isEmpty) return Path();
  final corners = [
    strip.topLeft,
    strip.topRight,
    strip.bottomRight,
    strip.bottomLeft,
  ];
  return Path()..addPolygon([
    for (final (side, from) in corners.indexed)
      ..._edge(from, corners[(side + 1) % 4], side, seed, amplitude),
  ], true);
}

Iterable<Offset> _edge(
  Offset from,
  Offset to,
  int side,
  int seed,
  double amplitude,
) sync* {
  final along = to - from;
  final across = Offset(-along.dy, along.dx) / along.distance;
  final points = math.max(1, (along.distance / 10).round());
  for (var i = 0; i < points; i++) {
    final off = (noise(i, side, seed) - 0.5) * 2 * amplitude;
    yield from + along * (i / points) + across * off;
  }
}
