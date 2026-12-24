import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/noise.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/design/tape.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'cover.dart' show CoverShape;

/// The cover of an album or the picture of an artist, held on the page the way
/// a row and a card show it.
///
/// It fills the box it is given. What reaches past that box takes no room and
/// no press. A screen reader skips all of it.
///
/// A [CoverShape.square] one is turned by less than two degrees and held by a
/// strip of tape. From a width of 60 pixels on it has crop marks outside its
/// corners. A [CoverShape.round] one stands upright in a ring of typed dots.
class ItemCover extends StatelessWidget {
  const ItemCover({
    super.key,
    this.shape = CoverShape.square,
    this.isPlaying = false,
    this.showsLabel = true,
    this.seed = 0,
    required this.child,
  });

  final CoverShape shape;

  /// Whether something of the item is the current track. The tape or the ring
  /// is then in the first ink.
  ///
  /// From a width of 90 pixels on, a square cover also has the label 'Playing'
  /// at its left edge, a little tilted: near the bottom, or near the top where
  /// it is less than 130 pixels wide. The label has the colours of the dark
  /// theme in every theme, as covers have.
  final bool isPlaying;

  /// Whether the label 'Playing' may be seen. It gives way to what lies on the
  /// cover for a while.
  final bool showsLabel;

  /// Picks the turn, the place of the tape and the marks, so that neighbours
  /// are not held alike.
  final int seed;

  /// The picture itself, already cut to [shape].
  final Widget child;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: switch (shape) {
      .square => LayoutBuilder(
        builder: (context, room) => _taped(context, room.maxWidth),
      ),
      .round => CustomPaint(
        painter: _RingPainter(
          ink: context.osml.color(isPlaying ? .firstInk : .borderStrong),
          seed: seed,
        ),
        child: SizedBox.expand(child: child),
      ),
    },
  );

  Widget _taped(BuildContext context, double width) {
    final taped = Transform.rotate(
      angle: (noiseAt(seed, 1, 73) - 0.5) * _widestTurn * math.pi / 180,
      child: Tape.onCover(
        ink: isPlaying ? .firstInk : .borderStrong,
        seed: seed,
        child: CustomPaint(
          foregroundPainter: width >= _cropMarksFrom
              ? _CropMarksPainter(context.osml.color(.borderStrong))
              : null,
          child: SizedBox.expand(child: child),
        ),
      ),
    );
    if (!isPlaying || !showsLabel || width < _labelFrom) return taped;

    final isAtTop = width < _labelAtFootFrom;
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        taped,
        Positioned(
          left: -6,
          top: isAtTop ? 8 : null,
          bottom: isAtTop ? null : -1,
          child: const _PlayingLabel(),
        ),
      ],
    );
  }

  /// From this width on a cover has crop marks: that of a card has them, that
  /// of a row has not.
  static const _cropMarksFrom = 60.0;

  /// From this width on a cover has the label.
  static const _labelFrom = 90.0;

  /// From this width on the label leaves the top of the cover free.
  static const _labelAtFootFrom = 130.0;

  /// Between the covers that are turned most to either side, in degrees.
  static const _widestTurn = 3.2;
}

/// 'Playing' on a slip of printed paper, a little tilted. It is printed as the
/// covers are, in the colours of the dark theme.
class _PlayingLabel extends StatelessWidget {
  const _PlayingLabel();

  @override
  Widget build(BuildContext context) => OsmlTheme(
    tokens: OsmlTokens.dark,
    child: OsmlTextScaleCap(
      child: Transform.rotate(
        angle: -4 * math.pi / 180,
        child: Slab(
          ink: .plain,
          seed: 5,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(5, 2, 3, 2),
            child: SlabLabel(
              'PLAYING',
              style: OsmlTokens.dark
                  .type(.detail)
                  .copyWith(fontWeight: FontWeight.w700, letterSpacing: 1.4),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Prints the dots round the picture of an artist, outside its box.
class _RingPainter extends CustomPainter {
  const _RingPainter({required this.ink, required this.seed});

  final Color ink;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) =>
      InkMarks.kept(canvas, weight: FontWeight.w400)
        ..strikeRing(
          '::;:.:*:',
          size.center(Offset.zero),
          radius: size.shortestSide / 2 + 5,
          gap: 6,
          size: 9.5,
          ink: ink,
          seed: seed,
        )
        ..dispose();

  @override
  bool shouldRepaint(_RingPainter old) => ink != old.ink || seed != old.seed;
}

/// Prints the marks a sheet is cut along, outside the corners of a cover.
class _CropMarksPainter extends CustomPainter {
  const _CropMarksPainter(this.ink);

  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final marks = InkMarks.kept(canvas, weight: FontWeight.w500);
    final cut = (Offset.zero & size).inflate(3);
    for (final (corner, outward) in [
      (cut.topLeft, const Offset(-1, -1)),
      (cut.topRight, const Offset(1, -1)),
      (cut.bottomLeft, const Offset(-1, 1)),
      (cut.bottomRight, const Offset(1, 1)),
    ]) {
      marks
        ..strike('-', corner.translate(9 * outward.dx, 0), 11, ink)
        ..strike('|', corner.translate(0, 10 * outward.dy), 11, ink);
    }
    marks.dispose();
  }

  @override
  bool shouldRepaint(_CropMarksPainter old) => ink != old.ink;
}
