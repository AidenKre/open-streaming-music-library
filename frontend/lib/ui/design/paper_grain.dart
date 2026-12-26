import 'dart:math';

import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'noise.dart';
import 'osml_theme.dart';
import 'press.dart';
import 'printed_box.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The paper of a menu under [child]: a faint print in the colour of the text,
/// of specks, a few streaks and small gaps in the ink. It has no ground of its
/// own.
///
/// It ends a few pixels inside the edges. It is printed once into an image,
/// which equal ones share.
class PaperGrain extends StatelessWidget {
  const PaperGrain({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ink = context.osml.color(.text);
    return PrintedBox(
      look: (PaperGrain, ink),
      plates: (size) => [
        Plate(
          area: Offset.zero & size,
          draw: (press) => _print(press, size, ink),
        ),
      ],
      child: child,
    );
  }
}

/// How many square pixels of the paper have one speck.
const _areaOfSpeck = 330.0;

/// Specks, streaks down the paper, broken lines across it, and over them a thin
/// tone in blobs of about 22 by 16 pixels.
void _print(Press press, Size size, Color ink) {
  _specks(press, (Offset.zero & size).deflate(8), ink);
  _streaksDown(press, size, ink.withValues(alpha: 0.09));
  _linesAcross(press, size, ink.withValues(alpha: 0.1));
  press.field(
    (Offset.zero & size).deflate(5),
    tone: (at) => 1.6 * (smoothNoiseAt(at.dx / 22, at.dy / 16, 86) - 0.46),
    characters: .toner,
    color: ink.withValues(alpha: 0.08),
    seed: 87,
    grain: 0.1,
  );
}

/// Of 7 to 12 pixels, with 4 to 21% of the ink, most of them faint.
void _specks(Press press, Rect area, Color ink) {
  const seed = 81;
  final count = (area.width * area.height / _areaOfSpeck).round();
  for (var i = 0; i < count; i++) {
    final strength =
        noiseAt(i, 3, seed) * noiseAt(i, 6, seed) * noiseAt(i, 8, seed);
    press.type(
      pickCharacter(".,'`:;.,'`:;*+", noiseAt(i, 4, seed)),
      area.topLeft +
          Offset(
            noiseAt(i, 1, seed) * area.width,
            noiseAt(i, 2, seed) * area.height,
          ),
      size: 7 + 5 * noiseAt(i, 5, seed),
      weight: 400,
      color: ink.withValues(alpha: 0.04 + 0.17 * strength),
    );
  }
}

/// Three, each somewhere in a tenth of the width of its own.
void _streaksDown(Press press, Size size, Color color) {
  final streaks = Streaks(
    color: color,
    stretch: 60,
    bare: 0.45,
    missing: 0.3,
    seed: 83,
  );
  for (var i = 0; i < 3; i++) {
    streaks.print(
      press,
      i,
      x: size.width * (0.16 + 0.3 * i + 0.1 * noiseAt(i, 7, 82)),
      top: 8,
      bottom: size.height - 8,
    );
  }
}

/// Four, a quarter to two thirds as long as the paper is wide.
void _linesAcross(Press press, Size size, Color ink) {
  final marks = InkMarks(press.canvas, weight: FontWeight.w400);
  for (var i = 0; i < 4; i++) {
    final from = Offset(
      10 + noiseAt(i, 10, 87) * size.width * 0.4,
      12 + noiseAt(i, 9, 87) * (size.height - 24),
    );
    final length = size.width * (0.25 + 0.4 * noiseAt(i, 11, 87));
    marks.strikeLine(
      const MarkLine("-.~_,'", gap: 7, size: 9, missing: 0.4),
      from,
      Offset(min(from.dx + length, size.width - 10), from.dy),
      ink: ink,
      seed: 88 + i,
    );
  }
  marks.dispose();
}
