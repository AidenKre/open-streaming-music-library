import 'dart:math';

import 'package:flutter/widgets.dart';

import 'noise.dart';
import 'press.dart';
import 'tokens.dart';

/// What the ground of a page is printed in.
///
/// [grain] is the share of [ink] in the strongest speck on the open page. It is
/// as large as it can be with every text still readable on that speck.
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
  firstPlateInk: osml.color(.firstInkPlate),
  secondPlateInk: osml.color(.secondInkPlate),
  grain: _strongestGrain(osml),
);

double _strongestGrain(OsmlTokens osml) {
  const List<OsmlColor> texts = [.text, .textMuted, .error, .success, .warning];
  final paper = osml.color(.background);
  bool isReadableOn(double share) {
    final speck = Color.lerp(paper, osml.color(.text), share)!;
    return texts.every((text) => _contrast(osml.color(text), speck) >= 4.5);
  }

  var percent = 25;
  while (percent > 0 && !isReadableOn(percent / 100)) {
    percent--;
  }
  return percent / 100;
}

/// The contrast ratio of WCAG 2.
double _contrast(Color a, Color b) {
  final (first, second) = (a.computeLuminance(), b.computeLuminance());
  return (max(first, second) + 0.05) / (min(first, second) + 0.05);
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

/// Specks all over the page.
void _grain(
  Press press,
  Size size,
  Color Function(double share) shade, {
  required double strongest,
  required bool wide,
}) {
  const characters = ".,'`:;.,'`:;*+~-";
  const seed = 21;
  final perPixel = wide ? 498e-6 : 577e-6;
  final count = (size.width * size.height * perPixel).round();
  for (var i = 0; i < count; i++) {
    final character = (noiseAt(i, 4, seed) * characters.length).floor();
    press.type(
      characters[character],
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

/// Broken lines down the page.
void _streaks(Press press, Size size, Color color, {required bool wide}) {
  const characters = "|:!'.|;";
  final places = wide ? const [0.262, 0.688, 0.955] : const [0.36, 0.93];
  for (final (index, place) in places.indexed) {
    for (var y = 4; y < size.height; y += 9) {
      if (smoothNoiseAt(y / 110, index * 7.3, 31) < 0.42) continue;
      if (noiseAt(y, index, 32) < 0.25) continue;
      final character = (noiseAt(y, index, 33) * characters.length).floor();
      final aside = (noiseAt(y, index, 34) - 0.5) * 1.6;
      press.type(
        characters[character],
        Offset(place * size.width + aside, y.toDouble()),
        size: 10,
        weight: 400,
        color: color,
      );
    }
  }
}

/// The grey edge at the right and the wedge at the left, as of a sheet that lay
/// crooked on the copier.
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

/// The print in both plate inks along the right edge.
void _edge(Press press, Size size, GroundInks inks, {required bool wide}) {
  final width = wide ? 30.0 : 7.0;
  final area = Rect.fromLTWH(size.width - width, -18, width, size.height + 36);
  double tone(double u, double v) => wide
      ? u * u * (0.4 + 0.6 * smoothNoiseAt(v * 9, 1.3, 35))
      : u * (0.4 + 0.6 * smoothNoiseAt(v * 8, 2.1, 39));

  for (final (color, degrees, shift, seed) in [
    (inks.secondPlateInk, 75.0, Offset(-1, wide ? 19.8 : 20.8), 2),
    (inks.firstPlateInk, 15.0, const Offset(4, 3), 1),
  ]) {
    final halftone = Halftone(
      color: color,
      degrees: degrees,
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
