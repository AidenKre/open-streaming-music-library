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
    this.offLine = 0,
  });

  final String characters;

  /// About how far one mark is from the next.
  final double gap;

  final double size;

  /// The part of the marks that is left out, from 0 to 1.
  final double missing;

  /// How far above or below the line a mark may stand.
  final double offLine;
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
      if (noise(i, seed, 7) < line.missing) continue;
      final off = (noise(i, seed, 5) - 0.5) * 2 * line.offLine;
      strike(
        pickCharacter(line.characters, noise(i, seed, 3)),
        from + along * (i / gaps) + Offset(0, off),
        line.size,
        ink,
      );
    }
  }

  /// Fills [area] with rows of [characters] in turn, the middle of the first
  /// mark at its top left corner. Marks with their middle in [hidden] are left
  /// out.
  void strikeScreen(
    String characters,
    Rect area, {
    required Color ink,
    Rect hidden = Rect.zero,
  }) {
    for (var row = 0; row * 7 < area.height; row++) {
      final start = row.isOdd ? 2.6 : 0.0;
      for (var i = 0; i * 5.2 < area.width + 5.2; i++) {
        final center = area.topLeft + Offset(start + i * 5.2, row * 7);
        if (hidden.contains(center)) continue;
        strike(characters[(i + row) % characters.length], center, 10, ink);
      }
    }
  }

  void dispose() {
    for (final painter in _painters.values) {
      painter.dispose();
    }
  }
}
