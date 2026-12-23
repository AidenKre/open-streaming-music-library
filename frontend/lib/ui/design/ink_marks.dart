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

/// Prints single characters on a canvas as marks of ink.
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

  void dispose() {
    for (final painter in _painters.values) {
      painter.dispose();
    }
  }
}
