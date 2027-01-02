import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'contrast.dart';
import 'ink_marks.dart';
import 'kept_characters.dart';
import 'noise.dart';
import 'tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The characters that stand for the tones of a print, from light to heavy.
enum ToneCharacters {
  toner('.:;+x%#@'),
  heavy(r':;*?&$@M'),
  level('-~=+xX%#'),
  upright('|!1lI]H#'),
  slanted(r'/(){}&$@'),
  starry('^*+=%&@M'),
  round('.,coO08@'),
  lined('.-~+==##'),
  ticked("'`^\"*+%#"),
  hatched("'\"//(X%&"),
  hatchedBack(r'`,\\)Y$&'),
  posts(".'!|][H#");

  const ToneCharacters(this._lightToHeavy);

  /// Those of a halftone: strokes also where it is light, so that a thin print
  /// does not look like dust.
  static const halftone = [level, upright, slanted, starry];

  /// The weight each character is typed in.
  static const _weights = [
    300.0,
    340.0,
    380.0,
    430.0,
    500.0,
    580.0,
    680.0,
    800.0,
  ];

  final String _lightToHeavy;

  /// The character for [tone], from 0 to 1, with its weight.
  (String, double) at(double tone) =>
      lightToHeavy()[(tone.clamp(0.0, 0.999) * _weights.length).floor()];

  /// Every character with its weight.
  List<(String, double)> lightToHeavy() => _all[this]!;

  static final _all = {
    for (final characters in values)
      characters: [
        for (final (step, weight) in _weights.indexed)
          (characters._lightToHeavy[step], weight),
      ],
  };
}

/// How a second ink is laid over what is printed on [paper]: it adds light to
/// dark paper and takes light from light paper.
BlendMode overprintOn(Color paper) => switch (brightnessOf(paper)) {
  .light => .multiply,
  .dark => .screen,
};

/// Prints what [draw] types in [area] into an image with [pixelRatio] pixels
/// per logical pixel.
ui.Image printImage(
  Rect area,
  double pixelRatio,
  void Function(Press press) draw,
) {
  final recorder = ui.PictureRecorder();
  final press = Press(Canvas(recorder));
  press.canvas
    ..scale(pixelRatio)
    ..translate(-area.left, -area.top);
  draw(press);
  final picture = recorder.endRecording();
  final image = picture.toImageSync(
    (area.width * pixelRatio).ceil(),
    (area.height * pixelRatio).ceil(),
  );
  picture.dispose();
  press._dispose();
  return image;
}

/// Types characters of the text typeface on the [canvas] of an image.
///
/// These are laid out for one image and dropped with it, and so may have any
/// size, weight and shade. `InkMarks` prints in one weight on any canvas and
/// keeps its characters until its owner drops them.
class Press {
  Press(this.canvas);

  final Canvas canvas;

  final _kept = KeptCharacters<(String, double, double, Color)>();

  /// Types [character] with the middle of its cell [at] a place.
  void type(
    String character,
    Offset at, {
    required double size,
    required double weight,
    required Color color,
  }) {
    final painter = _kept.laidOut(
      (character, size, weight, color),
      () => TextSpan(
        text: character,
        style: TextStyle(
          fontFamily: OsmlTypeface.text.family,
          fontSize: size,
          fontVariations: [FontVariation.weight(weight)],
          height: 1.305,
          color: color,
        ),
      ),
    );
    painter.paint(canvas, at - painter.size.center(Offset.zero));
  }

  /// Fills [area] with [characters] in upright rows. [tone] gives how heavy the
  /// print is at a place, from 0 to 1, and [grain] how far apart chance may
  /// bring two equal tones, so that stray characters stand also where the tone
  /// is 0.
  void field(
    Rect area, {
    required double Function(Offset at) tone,
    required ToneCharacters characters,
    required Color color,
    required int seed,
    required double grain,
  }) {
    const cell = Size(6, 9);
    final columns = area.width ~/ cell.width;
    final rows = area.height ~/ cell.height;
    for (var row = 0; row < rows; row++) {
      for (var column = 0; column < columns; column++) {
        final at =
            area.topLeft +
            Offset((column + 0.5) * cell.width, (row + 0.5) * cell.height);
        final heaviness = tone(at) + (noiseAt(column, row, seed) - 0.5) * grain;
        if (heaviness <= 0.02) continue;
        final (character, weight) = characters.at(heaviness);
        type(character, at, size: 10.5, weight: weight, color: color);
      }
    }
  }

  /// Lays what [draw] types on the canvas as one sheet at [strength], from 0 to
  /// 1, so that characters that touch do not add up.
  void layer({
    required double strength,
    BlendMode blend = .srcOver,
    double blur = 0,
    required void Function() draw,
  }) {
    canvas.saveLayer(
      null,
      Paint()
        ..blendMode = blend
        ..color = const Color(0xFF000000).withValues(alpha: strength)
        ..imageFilter = blur == 0
            ? null
            : ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur),
    );
    draw();
    canvas.restore();
  }

  /// Lays a [layer] over a faint blurred copy of it, as ink that ran into the
  /// paper.
  void bledLayer({
    required double strength,
    required BlendMode blend,
    required void Function() draw,
  }) {
    layer(strength: strength * 0.4, blend: blend, blur: 2.2, draw: draw);
    layer(strength: strength, blend: blend, draw: draw);
  }

  void _dispose() => _kept.dispose();
}

/// Broken lines down a page, one mark every 9 pixels.
class Streaks {
  const Streaks({
    required this.color,
    required this.stretch,
    required this.bare,
    required this.missing,
    required this.seed,
  });

  final Color color;

  /// About how long a printed or a bare stretch is, in logical pixels.
  final double stretch;

  /// How much of a line is bare stretches, from 0 to 1.
  final double bare;

  /// The part of the other marks that is left out, from 0 to 1.
  final double missing;

  /// Picks the marks, with the three seeds after it.
  final int seed;

  /// Prints line number [index] at [x], from [top] down to above [bottom].
  void print(
    Press press,
    int index, {
    required double x,
    required int top,
    required double bottom,
  }) {
    for (var y = top; y < bottom; y += 9) {
      if (smoothNoiseAt(y / stretch, index * 7.3, seed) < bare) continue;
      if (noiseAt(y, index, seed + 1) < missing) continue;
      final aside = (noiseAt(y, index, seed + 3) - 0.5) * 1.6;
      press.type(
        pickCharacter("|:!'.|;", noiseAt(y, index, seed + 2)),
        Offset(x + aside, y.toDouble()),
        size: 10,
        weight: 400,
        color: color,
      );
    }
  }
}

/// The two inks that a halftone in two plates is printed in.
enum PlateInk {
  second(.secondInkPlate, degrees: 75),
  first(.firstInkPlate, degrees: 15);

  const PlateInk(this.color, {required double degrees}) : _degrees = degrees;

  final OsmlColor color;

  /// How far the grid is turned, that of each ink another way.
  final double _degrees;

  /// How far the plate of [first] is out of register, on every print. That of
  /// [second] differs from one to the next.
  static const firstRegister = Offset(4, 3);
}

/// A print in one ink whose characters stand on a turned grid and grow with
/// the tone.
class Halftone {
  const Halftone({
    required this.plate,
    required this.color,
    required this.cell,
    required this.size,
    required this.seed,
  });

  final PlateInk plate;

  /// What [plate] is in the theme.
  final Color color;

  /// The distance of two characters in a row, and that of two rows.
  final Size cell;

  /// The type size at the middle of the tones.
  final double size;

  final int seed;

  /// Prints over [area]. [tone] gives how heavy the print is, from 0 for none
  /// to 1, at a place given as parts of the width and the height. Nothing is
  /// typed in [hidden].
  void print(
    Press press,
    Rect area, {
    required double Function(double u, double v) tone,
    Rect hidden = Rect.zero,
  }) {
    final along = Offset.fromDirection(plate._degrees * pi / 180);
    final down = Offset(-along.dy, along.dx);
    final reach = area.size.bottomRight(Offset.zero).distance / 2;
    final columns = (reach / cell.width).ceil() + 1;
    final rows = (reach / cell.height).ceil() + 1;
    for (var row = -rows; row <= rows; row++) {
      for (var column = -columns; column <= columns; column++) {
        final at =
            area.center +
            along * ((column + (row.isOdd ? 0.5 : 0)) * cell.width) +
            down * (row * cell.height);
        if (!area.contains(at) || hidden.contains(at)) continue;
        final plain = tone(
          (at.dx - area.left) / area.width,
          (at.dy - area.top) / area.height,
        );
        if (plain > 0.02) _type(press, at, column, row, plain);
      }
    }
  }

  void _type(Press press, Offset at, int column, int row, double plain) {
    final tone = plain + (noiseAt(column, row, seed) - 0.5) * 0.1;
    if (tone < 0.07) return;
    final region = smoothNoiseAt(column / 9 + seed * 3.7, row / 6, seed + 90);
    const kinds = ToneCharacters.halftone;
    final characters = kinds[(region * kinds.length).floor()];
    final (character, weight) = characters.at(tone);
    press.type(
      character,
      at,
      size: (size * (0.6 + 0.55 * tone) * 2).round() / 2,
      weight: weight,
      color: color,
    );
  }
}
