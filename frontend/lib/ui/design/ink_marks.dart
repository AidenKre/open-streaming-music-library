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

/// Prints single characters as marks of ink. It lays each out once and keeps
/// it for all its marks, on every canvas.
class InkMarks {
  /// The size each character is laid out in.
  static const _fontSize = 10.0;

  final _painters = <(String, Color, FontWeight), TextPainter>{};

  /// Prints [character] on [canvas] in the type size [size], with its middle at
  /// [center] and turned clockwise by [turn] radians.
  void strike(
    Canvas canvas,
    String character,
    Offset center,
    double size,
    Color ink, {
    required FontWeight weight,
    double turn = 0,
  }) {
    final painter = _painters[(character, ink, weight)] ??= TextPainter(
      text: TextSpan(
        text: character,
        style: TextStyle(
          fontFamily: OsmlTypeface.text.family,
          fontSize: _fontSize,
          fontWeight: weight,
          color: ink,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    canvas
      ..save()
      ..translate(center.dx, center.dy)
      ..rotate(turn)
      ..scale(size / _fontSize);
    painter.paint(canvas, -painter.size.center(Offset.zero));
    canvas.restore();
  }

  void dispose() {
    for (final painter in _painters.values) {
      painter.dispose();
    }
  }
}
