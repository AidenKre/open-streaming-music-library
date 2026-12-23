import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'rough_cut.dart';
import 'tokens.dart';
import 'typed_frame.dart';

/// A frame typed along the four edges of [child], with a '+' on each corner.
///
/// The marks stand on the edges, half of each outside. The frame takes no room
/// and no press: [child] is laid out and pressed as without it.
class Box extends StatelessWidget {
  const Box({
    super.key,
    this.marks = FrameMarks.plain,
    this.color = OsmlColor.borderStrong,
    this.filled = false,
    this.seed = 0,
    this.cut,
    required this.child,
  });

  final FrameMarks marks;

  /// What the frame is typed in.
  final OsmlColor color;

  /// Whether paper in [OsmlColor.panel] lies under [child]; without it what is
  /// behind the box shows.
  final bool filled;

  /// Picks the marks of the frame, so that boxes in a row are not typed alike.
  final int seed;

  /// How the edges of the paper wander, up to `amplitude` pixels off the line;
  /// null for 1.4 pixels, picked by [seed].
  final ({int seed, double amplitude})? cut;

  final Widget child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: filled
        ? _PaperPainter(
            color: context.osml.color(.panel),
            cut: cut ?? (seed: seed, amplitude: 1.4),
          )
        : null,
    foregroundPainter: _FramePainter(
      marks: marks,
      ink: context.osml.color(color),
      seed: seed,
    ),
    child: child,
  );
}

class _PaperPainter extends CustomPainter {
  const _PaperPainter({required this.color, required this.cut});

  final Color color;
  final ({int seed, double amplitude}) cut;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    cutRoughly(Offset.zero & size, seed: cut.seed, amplitude: cut.amplitude),
    Paint()..color = color,
  );

  @override
  bool shouldRepaint(_PaperPainter old) => color != old.color || cut != old.cut;

  @override
  bool hitTest(Offset position) => false;
}

class _FramePainter extends CustomPainter {
  const _FramePainter({
    required this.marks,
    required this.ink,
    required this.seed,
  });

  final FrameMarks marks;
  final Color ink;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) => paintFrame(
    canvas,
    Offset.zero & size,
    marks: marks,
    ink: ink,
    seed: seed,
  );

  @override
  bool shouldRepaint(_FramePainter old) =>
      marks != old.marks || ink != old.ink || seed != old.seed;
}
