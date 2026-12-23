import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'noise.dart';
import 'tokens.dart';

/// The one of [characters] that stands [part] of the way along them, with
/// [part] from 0 up to 1.
String pickCharacter(String characters, double part) =>
    characters[(part * characters.length).floor()];

/// How a line is typed: each mark is one of [characters], picked at random.
class MarkLine {
  const MarkLine(
    this.characters, {
    required this.gap,
    required this.size,
    this.missing = 0,
  });

  final String characters;

  /// About how far one mark is from the next.
  final double gap;

  final double size;

  /// The part of the marks that is left out, from 0 to 1.
  final double missing;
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

  /// Prints [line] from [from] to [to], its marks picked by [seed].
  void strikeLine(
    MarkLine line,
    Offset from,
    Offset to, {
    required Color ink,
    required int seed,
  }) {
    final along = to - from;
    final gaps = math.max(1, (along.distance / line.gap).round());
    for (var i = 0; i <= gaps; i++) {
      if (noiseAt(i, seed, 7) < line.missing) continue;
      strike(
        pickCharacter(line.characters, noiseAt(i, seed, 3)),
        from + along * (i / gaps),
        line.size,
        ink,
      );
    }
  }

  void dispose() {
    for (final painter in _painters.values) {
      painter.dispose();
    }
  }
}
