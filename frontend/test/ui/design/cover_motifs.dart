import 'dart:math' as math;

import 'package:flutter/widgets.dart';

// Pictures of 100 by 100 pixels, in the shapes that the covers on the approved
// pages have.

/// A [disc] before a strip of [sky] and a [band] under it. What lies under the
/// band is [sea], and has the colour of the [ground] where that is null.
void drawDiscBeforeBands(
  Canvas canvas, {
  required Color ground,
  required Color sky,
  required Color band,
  required Color disc,
  Color? sea,
}) => canvas
  ..drawColor(ground, BlendMode.src)
  ..drawRect(const Rect.fromLTWH(0, 26, 100, 19), Paint()..color = sky)
  ..drawRect(const Rect.fromLTWH(0, 45, 100, 12), Paint()..color = band)
  ..drawRect(
    const Rect.fromLTWH(0, 57, 100, 43),
    Paint()..color = sea ?? ground,
  )
  ..drawCircle(const Offset(50, 38), 22, Paint()..color = disc);

/// Slanting stripes, each beginning at one of [from] on the top edge.
typedef SlantingStripes = ({Color ink, double width, List<double> from});

/// A [disc] on stripes that go down to the right, [falling], under others that
/// go down to the left, [rising].
void drawDiscOnStripes(
  Canvas canvas, {
  required Color ground,
  required SlantingStripes falling,
  required SlantingStripes rising,
  required Color disc,
}) {
  canvas.drawColor(ground, BlendMode.src);
  for (final (stripes, slant) in [(falling, 100.0), (rising, -100.0)]) {
    final paint = Paint()
      ..color = stripes.ink
      ..strokeWidth = stripes.width;
    for (final x in stripes.from) {
      canvas.drawLine(Offset(x, 0), Offset(x + slant, 100), paint);
    }
  }
  canvas.drawCircle(const Offset(65, 40), 22, Paint()..color = disc);
}

/// Rays in the colour of [ray], [count] of them, round a small [disc]. The
/// first one begins at the left and goes up.
void drawRays(
  Canvas canvas, {
  required int count,
  required Color ground,
  required Color ray,
  required Color disc,
}) {
  const middle = Offset(50, 50);
  final step = math.pi / count;
  canvas.drawColor(ground, BlendMode.src);
  for (var i = 0; i < count; i++) {
    canvas.drawArc(
      Rect.fromCircle(center: middle, radius: 75),
      math.pi + 2 * i * step,
      step,
      true,
      Paint()..color = ray,
    );
  }
  canvas.drawCircle(middle, 10, Paint()..color = disc);
}

/// Waves in three [inks], one below the other, and again after a gap.
void drawWaves(
  Canvas canvas, {
  required Color ground,
  required (Color, Color, Color) inks,
}) {
  canvas.drawColor(ground, BlendMode.src);
  final (first, second, third) = inks;
  for (final top in const [-37.0, 20.0, 77.0]) {
    for (final (band, ink) in [first, second, third].indexed) {
      final y = top + 14 * band;
      canvas.drawPath(
        Path()
          ..moveTo(0, y)
          ..cubicTo(30, y + 34, 26, y - 26, 44, y - 8)
          ..cubicTo(58, y + 6, 60, y + 20, 100, y + 4),
        Paint()
          ..color = ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 14,
      );
    }
  }
}

/// [rings] of a radius, a width and an ink round one middle.
void drawRings(
  Canvas canvas, {
  required Color ground,
  required List<(double, double, Color)> rings,
}) {
  canvas.drawColor(ground, BlendMode.src);
  for (final (radius, width, ink) in rings) {
    canvas.drawCircle(
      const Offset(47, 50),
      radius,
      Paint()
        ..color = ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = width,
    );
  }
}

/// A [pale] ring on the colour of [left], and a pale bar from it across upright
/// [stripes]. The two halves meet at [edge].
void drawSplit(
  Canvas canvas, {
  required Color ground,
  required Color left,
  required Color stripes,
  required Color pale,
  double edge = 47,
}) {
  final striped = Paint()..color = stripes;
  canvas
    ..drawColor(ground, BlendMode.src)
    ..drawRect(Rect.fromLTWH(0, 0, edge, 100), Paint()..color = left)
    ..drawRect(const Rect.fromLTWH(62.5, 0, 12.5, 100), striped)
    ..drawRect(const Rect.fromLTWH(87.5, 0, 12.5, 100), striped)
    ..drawRect(Rect.fromLTWH(edge, 40, 100 - edge, 12), Paint()..color = pale)
    ..drawCircle(
      const Offset(25, 50),
      20,
      Paint()
        ..color = pale
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8,
    );
}

/// A [near] and a [far] mountain under a [disc] in the [sky], on [ground].
void drawMountains(
  Canvas canvas, {
  required Color ground,
  required Color sky,
  required Color disc,
  required Color far,
  required Color near,
}) => canvas
  ..drawColor(ground, BlendMode.src)
  ..drawRect(const Rect.fromLTWH(0, 0, 100, 40), Paint()..color = sky)
  ..drawCircle(const Offset(51, 25), 12, Paint()..color = disc)
  ..drawPath(
    Path()..addPolygon(const [
      Offset(71, 27),
      Offset(80, 42),
      Offset(62, 42),
    ], true),
    Paint()..color = far,
  )
  ..drawPath(
    Path()..addPolygon(const [
      Offset(31, 28),
      Offset(51, 50),
      Offset(30, 86),
      Offset(2, 82),
      Offset(2, 58),
    ], true),
    Paint()..color = near,
  );

/// Four rows of four squares in the colours of [inks].
void drawBlocks(Canvas canvas, List<List<Color>> inks) {
  for (final (row, line) in inks.indexed) {
    for (final (column, ink) in line.indexed) {
      canvas.drawRect(
        Rect.fromLTWH(25.0 * column, 25.0 * row, 25, 25),
        Paint()..color = ink,
      );
    }
  }
}
