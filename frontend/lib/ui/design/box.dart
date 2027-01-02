import 'package:flutter/widgets.dart';

import 'cut_paper.dart';
import 'osml_theme.dart';
import 'tokens.dart';
import 'typed_frame.dart';

// The measures here are from the approved drawing: see tokens.dart.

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

  /// How the paper is cut; null for edges that wander 1.4 pixels, picked by
  /// [seed].
  final PaperCut? cut;

  final Widget child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: filled
        ? CutPaperPainter(
            color: context.osml.color(.panel),
            cut: cut ?? (seed: seed, amplitude: 1.4),
          )
        : null,
    foregroundPainter: FramePainter(
      marks: marks,
      ink: context.osml.color(color),
      seed: seed,
    ),
    child: child,
  );
}
