import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'rough_cut.dart';
import 'tokens.dart';
import 'typed_frame.dart';

/// A frame typed along the four edges of [child], with a '+' on each corner.
///
/// The marks stand on the edges, half of each outside. The frame takes no room
/// and no press.
class FieldFrame extends StatelessWidget {
  const FieldFrame({
    super.key,
    required this.marks,
    required this.ink,
    required this.seed,
    this.hasPatch = false,
    required this.child,
  });

  final FrameMarks marks;
  final OsmlColor ink;

  /// Picks the marks, so that frames below each other are not typed alike.
  final int seed;

  /// Whether a patch in [OsmlColor.panel] lies under [child].
  final bool hasPatch;

  final Widget child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _FramePainter(
      marks: marks,
      ink: context.osml.color(ink),
      seed: seed,
      patch: hasPatch ? context.osml.color(.panel) : null,
    ),
    child: child,
  );
}

class _FramePainter extends CustomPainter {
  const _FramePainter({
    required this.marks,
    required this.ink,
    required this.seed,
    required this.patch,
  });

  final FrameMarks marks;
  final Color ink;
  final int seed;
  final Color? patch;

  @override
  void paint(Canvas canvas, Size size) {
    final frame = Offset.zero & size;
    if (patch case final patch?) {
      canvas.drawPath(
        cutRoughly(frame, seed: 14, amplitude: 0.8),
        Paint()..color = patch,
      );
    }

    paintFrame(canvas, frame, marks: marks, ink: ink, seed: seed);
  }

  @override
  bool shouldRepaint(_FramePainter old) =>
      marks != old.marks ||
      ink != old.ink ||
      seed != old.seed ||
      patch != old.patch;
}
