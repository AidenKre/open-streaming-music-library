import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// A number from 0 up to 1 that looks random and is the same every time for
/// the same [a], [b] and [salt], so that a print never changes by itself.
double noise(int a, int b, int salt) {
  const bits = 0x7FFFFFFF;
  var hash = (a * 374761393 + b * 668265263 + salt * 974634811) & bits;
  hash = ((hash ^ (hash >> 13)) * 1274126177) & bits;
  hash = ((hash ^ (hash >> 15)) * 2246822519) & bits;
  return ((hash ^ (hash >> 16)) & 0xFFFFFF) / 0x1000000;
}

/// [paper] as cut out by hand: its edges wander up to [wander] pixels off the
/// line, for each [seed] in another way.
Path roughlyCut(Rect paper, {required int seed, required double wander}) {
  final corners = [
    paper.topLeft,
    paper.topRight,
    paper.bottomRight,
    paper.bottomLeft,
  ];
  return Path()..addPolygon([
    for (final (side, from) in corners.indexed)
      ..._edge(from, corners[(side + 1) % 4], side, seed, wander),
  ], true);
}

Iterable<Offset> _edge(
  Offset from,
  Offset to,
  int side,
  int seed,
  double wander,
) sync* {
  final along = to - from;
  final across = Offset(-along.dy, along.dx) / along.distance;
  final points = math.max(1, (along.distance / 10).round());
  for (var i = 0; i < points; i++) {
    final off = (noise(i, side, seed) - 0.5) * 2 * wander;
    yield from + along * (i / points) + across * off;
  }
}

/// Prints characters on a canvas as marks of ink.
class InkMarks {
  InkMarks(this._canvas, {required FontWeight weight}) : _weight = weight;

  /// The size each character is laid out in, once for all its marks.
  static const _fontSize = 10.0;

  final Canvas _canvas;
  final FontWeight _weight;
  final _painters = <(String, Color), TextPainter>{};

  /// Prints [character] in the type size [size] with its middle at [center].
  void strike(String character, Offset center, double size, Color ink) {
    final painter = _painters[(character, ink)] ??= TextPainter(
      text: TextSpan(
        text: character,
        style: TextStyle(
          fontFamily: OsmlTypeface.text.family,
          fontSize: _fontSize,
          fontWeight: _weight,
          color: ink,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    _canvas
      ..save()
      ..translate(center.dx, center.dy)
      ..scale(size / _fontSize);
    painter.paint(_canvas, -painter.size.center(Offset.zero));
    _canvas.restore();
  }

  /// Prints a level row of marks with the middle of the first at [from] and of
  /// the last [length] further right, about [gap] apart. [character] says what
  /// stands at each place, counted from 0; null leaves it empty.
  void strikeRow(
    Offset from,
    double length, {
    required double gap,
    required double size,
    required Color ink,
    required String? Function(int place) character,
  }) {
    final gaps = math.max(1, (length / gap).round());
    for (var place = 0; place <= gaps; place++) {
      if (character(place) case final character?) {
        strike(character, from.translate(length * place / gaps, 0), size, ink);
      }
    }
  }

  void dispose() {
    for (final painter in _painters.values) {
      painter.dispose();
    }
  }
}
