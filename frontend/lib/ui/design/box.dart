import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'osml_theme.dart';
import 'rough_cut.dart';
import 'tokens.dart';

/// A frame typed along the four edges of [child], with a '+' on each corner.
///
/// The marks stand on the edges, half of each outside. The frame takes no room
/// and no press: [child] is laid out and pressed as without it.
class Box extends StatelessWidget {
  const Box({
    super.key,
    this.color = OsmlColor.borderStrong,
    this.filled = false,
    this.seed = 0,
    required this.child,
  });

  /// What the frame is typed in.
  final OsmlColor color;

  /// Whether paper in [OsmlColor.panel] lies under [child]; without it what is
  /// behind the box shows.
  final bool filled;

  /// Picks the marks of the frame, so that boxes in a row are not typed alike.
  final int seed;

  final Widget child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: filled
        ? _PaperPainter(color: context.osml.color(.panel), seed: seed)
        : null,
    foregroundPainter: _FramePainter(
      ink: context.osml.color(color),
      seed: seed,
    ),
    child: child,
  );
}

class _PaperPainter extends CustomPainter {
  const _PaperPainter({required this.color, required this.seed});

  final Color color;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    cutRoughly(Offset.zero & size, seed: seed, amplitude: 1.4),
    Paint()..color = color,
  );

  @override
  bool shouldRepaint(_PaperPainter old) =>
      color != old.color || seed != old.seed;

  @override
  bool hitTest(Offset position) => false;
}

class _FramePainter extends CustomPainter {
  const _FramePainter({required this.ink, required this.seed});

  final Color ink;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) {
    final frame = Offset.zero & size;
    final marks = InkMarks(canvas, weight: FontWeight.w400);

    const fromCorner = Offset(7, 0);
    for (final (i, (left, right)) in [
      (frame.topLeft, frame.topRight),
      (frame.bottomLeft, frame.bottomRight),
    ].indexed) {
      marks.strikeLine(
        const MarkLine('------=--~-', gap: 6, size: 10.5, missing: 0.04),
        left + fromCorner,
        right - fromCorner,
        ink: ink,
        seed: seed + i,
      );
    }

    const belowCorner = Offset(0, 9);
    for (final (i, (top, bottom)) in [
      (frame.topLeft, frame.bottomLeft),
      (frame.topRight, frame.bottomRight),
    ].indexed) {
      marks.strikeLine(
        const MarkLine('||||:|!|', gap: 9, size: 10.5),
        top + belowCorner,
        bottom - belowCorner,
        ink: ink,
        seed: seed + 2 + i,
      );
    }
    marks.dispose();

    final corners = InkMarks(canvas, weight: FontWeight.w500);
    for (final corner in [
      frame.topLeft,
      frame.topRight,
      frame.bottomLeft,
      frame.bottomRight,
    ]) {
      corners.strike('+', corner, 11, ink);
    }
    corners.dispose();
  }

  @override
  bool shouldRepaint(_FramePainter old) => ink != old.ink || seed != old.seed;
}
