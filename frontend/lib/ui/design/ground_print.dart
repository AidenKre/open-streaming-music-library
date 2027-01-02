import 'dart:math';

import 'package:flutter/widgets.dart';

import 'contrast.dart';
import 'ink_marks.dart';
import 'noise.dart';
import 'press.dart';
import 'tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// What the ground of a page is printed in.
///
/// [grain] is the share of [ink] in the strongest speck on the open page. It is
/// as large as it can be with every one of [OsmlColor.textsOnPage] still
/// readable on that speck.
typedef GroundInks = ({
  Color paper,
  Color ink,
  Color firstPlateInk,
  Color secondPlateInk,
  double grain,
});

GroundInks groundInksOf(OsmlTokens osml) => (
  paper: osml.color(.background),
  ink: osml.color(.text),
  firstPlateInk: osml.color(PlateInk.first.color),
  secondPlateInk: osml.color(PlateInk.second.color),
  grain: _strongestGrain(osml),
);

double _strongestGrain(OsmlTokens osml) {
  final paper = osml.color(.background);
  bool isReadableOn(double share) {
    final speck = Color.lerp(paper, osml.color(.text), share)!;
    return OsmlColor.textsOnPage.every(
      (text) => contrastRatio(osml.color(text), speck) >= 4.5,
    );
  }

  var percent = 25;
  while (percent > 0 && !isReadableOn(percent / 100)) {
    percent--;
  }
  return percent / 100;
}

/// Prints the ground of a page of a [size].
void printGround(
  Press press,
  Size size,
  GroundInks inks, {
  required bool wide,
}) {
  final (:paper, :ink, :firstPlateInk, :secondPlateInk, :grain) = inks;
  press.canvas.drawColor(paper, .src);
  // Every shade is opaque, so that no two of them add up under a text.
  void dirt(Color Function(double share) shade) {
    _grain(press, size, shade, strongest: grain, wide: wide);
    _streaks(press, size, shade(min(0.16, grain)), wide: wide);
    if (wide) _crookedSheet(press, size, shade);
  }

  press.canvas
    ..save()
    ..translate(-6, 8);
  dirt((share) => Color.lerp(paper, secondPlateInk, 0.7 * share)!);
  press.canvas.restore();
  dirt((share) => Color.lerp(paper, ink, share)!);
  _edge(press, size, inks, wide: wide);
}

/// How many specks a pixel of the page has.
const _specksPerPixelOnWide = 498e-6;
const _specksPerPixel = 577e-6;

/// Where the streaks run down the page, in parts of its width.
const _streakPlacesOnWide = [0.262, 0.688, 0.955];
const _streakPlaces = [0.36, 0.93];

/// Specks all over the page, of 8 to 13 pixels and from a fifth of the
/// [strongest] shade up to it, most of them faint.
void _grain(
  Press press,
  Size size,
  Color Function(double share) shade, {
  required double strongest,
  required bool wide,
}) {
  const characters = ".,'`:;.,'`:;*+~-";
  const seed = 21;
  final perPixel = wide ? _specksPerPixelOnWide : _specksPerPixel;
  final count = (size.width * size.height * perPixel).round();
  for (var i = 0; i < count; i++) {
    press.type(
      pickCharacter(characters, noiseAt(i, 4, seed)),
      Offset(
        noiseAt(i, 1, seed) * size.width,
        noiseAt(i, 2, seed) * size.height,
      ),
      size: 8 + 5 * noiseAt(i, 5, seed),
      weight: 400,
      color: shade(strongest * (0.2 + 0.8 * pow(noiseAt(i, 3, seed), 2.2))),
    );
  }
}

void _streaks(Press press, Size size, Color color, {required bool wide}) {
  final places = wide ? _streakPlacesOnWide : _streakPlaces;
  final streaks = Streaks(
    color: color,
    stretch: 110,
    bare: 0.42,
    missing: 0.25,
    seed: 31,
  );
  for (final (index, place) in places.indexed) {
    streaks.print(
      press,
      index,
      x: place * size.width,
      top: 4,
      bottom: size.height,
    );
  }
}

/// The grey edge at the right, 34 pixels wide and heaviest at the side of the
/// page, and the wedge at the left, from 3 pixels at the top to 23 at the foot:
/// as of a sheet that lay crooked on the copier. Slow noise down the page makes
/// both uneven.
void _crookedSheet(Press press, Size size, Color Function(double share) shade) {
  const edge = 34.0;
  final left = size.width - edge;
  press
    ..field(
      Rect.fromLTWH(left, 0, edge, size.height),
      tone: (at) {
        final across = (at.dx - left) / edge;
        return across *
            across *
            (0.35 + 0.65 * smoothNoiseAt(at.dy / 70, 1.3, 35));
      },
      characters: .heavy,
      color: shade(0.26),
      seed: 36,
      grain: 0.3,
    )
    ..field(
      Rect.fromLTWH(0, 0, 30, size.height),
      tone: (at) {
        final width = 3 + 20 * at.dy / size.height;
        if (at.dx >= width) return 0;
        return (0.85 - 0.5 * at.dx / width) *
            (0.5 + 0.5 * smoothNoiseAt(at.dy / 50, 2.2, 37));
      },
      characters: .toner,
      color: shade(0.24),
      seed: 38,
      grain: 0.3,
    );
}

/// The print in both plate inks along the right edge, which thins out to the
/// left and is uneven down the page.
void _edge(Press press, Size size, GroundInks inks, {required bool wide}) {
  final width = wide ? 30.0 : 7.0;
  final area = Rect.fromLTWH(size.width - width, -18, width, size.height + 36);
  double tone(double u, double v) => wide
      ? u * u * (0.4 + 0.6 * smoothNoiseAt(v * 9, 1.3, 35))
      : u * (0.4 + 0.6 * smoothNoiseAt(v * 8, 2.1, 39));

  for (final (PlateInk plate, color, shift, seed) in [
    (.second, inks.secondPlateInk, Offset(-1, wide ? 19.8 : 20.8), 2),
    (.first, inks.firstPlateInk, PlateInk.firstRegister, 1),
  ]) {
    final halftone = Halftone(
      plate: plate,
      color: color,
      cell: wide ? const Size(6.6, 9) : const Size(5.6, 8),
      size: wide ? 11.5 : 10,
      seed: seed,
    );
    press.layer(
      strength: 0.6,
      blend: overprintOn(inks.paper),
      draw: () => halftone.print(press, area.shift(shift), tone: tone),
    );
  }
}
