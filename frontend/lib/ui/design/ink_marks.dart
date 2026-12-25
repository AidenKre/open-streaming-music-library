import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'kept_characters.dart';
import 'noise.dart';
import 'tokens.dart';

/// The one of [characters] that stands [part] of the way along them, with
/// [part] from 0 up to 1.
String pickCharacter(String characters, double part) =>
    characters[(part * characters.length).floor()];

/// How a line is typed: each mark is one of [characters], picked at random, or
/// with [inTurn] one after the other from the first on.
class MarkLine {
  const MarkLine(
    this.characters, {
    required this.gap,
    required this.size,
    this.missing = 0,
    this.offLine = 0,
    this.inTurn = false,
  });

  final String characters;

  /// About how far one mark is from the next.
  final double gap;

  final double size;

  /// The part of the marks that is left out, from 0 to 1.
  final double missing;

  /// How far above or below the line a mark may stand.
  final double offLine;

  final bool inTurn;
}

/// Lays each character out once and keeps it for all its marks, on every
/// canvas, until the fonts change. Whoever holds it disposes of it.
class InkCharacters {
  /// The size each character is laid out in.
  static const _fontSize = 10.0;

  final _kept = KeptCharacters<(String, Color, FontWeight)>();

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
    final painter = _kept.laidOut(
      (character, ink, weight),
      () => TextSpan(
        text: character,
        style: TextStyle(
          fontFamily: OsmlTypeface.text.family,
          fontSize: _fontSize,
          fontWeight: weight,
          color: ink,
        ),
      ),
    );
    canvas
      ..save()
      ..translate(center.dx, center.dy)
      ..rotate(turn)
      ..scale(size / _fontSize);
    painter.paint(canvas, -painter.size.center(Offset.zero));
    canvas.restore();
  }

  void dispose() => _kept.dispose();
}

/// Prints characters on one canvas as marks of ink, all in one weight.
class InkMarks {
  /// For inks that vary freely: [dispose] frees the marks.
  InkMarks(this._canvas, {required FontWeight weight})
    : _weight = weight,
      _characters = InkCharacters();

  /// For a few inks that are printed again and again: each mark is laid out
  /// once for all prints until the fonts change, and [dispose] leaves it.
  InkMarks.kept(this._canvas, {required FontWeight weight})
    : _weight = weight,
      _characters = _kept;

  InkMarks.asLetters(this._canvas, {required FontWeight weight})
    : _weight = weight,
      _characters = throw UnimplementedError();

  static final _kept = InkCharacters();

  final Canvas _canvas;
  final FontWeight _weight;
  final InkCharacters _characters;

  /// Prints [character] in the type size [size] with its middle at [center].
  void strike(String character, Offset center, double size, Color ink) =>
      _characters.strike(
        _canvas,
        character,
        center,
        size,
        ink,
        weight: _weight,
      );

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
      final off = (noiseAt(i, seed, 5) - 0.5) * 2 * line.offLine;
      final characters = line.characters;
      strike(
        line.inTurn
            ? characters[i % characters.length]
            : pickCharacter(characters, noiseAt(i, seed, 3)),
        from + along * (i / gaps) + Offset(0, off),
        line.size,
        ink,
      );
    }
  }

  /// Prints a ring of [radius] round [middle], its marks picked from
  /// [characters] by [seed] and about [gap] apart.
  void strikeRing(
    String characters,
    Offset middle, {
    required double radius,
    required double gap,
    required double size,
    required Color ink,
    required int seed,
  }) {
    final count = (2 * math.pi * radius / gap).round();
    for (var i = 0; i < count; i++) {
      strike(
        pickCharacter(characters, noiseAt(i, seed, 91)),
        middle + Offset.fromDirection(2 * math.pi * i / count, radius),
        size,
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
    if (!identical(_characters, _kept)) _characters.dispose();
  }
}
