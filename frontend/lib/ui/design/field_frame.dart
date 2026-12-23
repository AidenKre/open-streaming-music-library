import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'osml_theme.dart';
import 'rough_cut.dart';
import 'tokens.dart';

/// The marks the edges of a [FieldFrame] are typed in.
enum FrameMarks {
  /// Closed, for what has the focus.
  closed(level: '=', upright: '|'),

  /// With wide gaps, for what waits to be typed in.
  broken(level: '- - - - -=- -', upright: ':'),

  /// [broken] without its heavier marks, for one of many fields in a form.
  brokenLightly(level: '- - - -', upright: ':'),

  /// Of a button inside a field.
  button(level: '------=--~-', upright: '||||:|!|');

  const FrameMarks({required String level, required String upright})
    : _level = level,
      _upright = upright;

  final String _level;
  final String _upright;
}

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

    final level = MarkLine(marks._level, gap: 6, size: 10.5, missing: 0.04);
    final upright = MarkLine(marks._upright, gap: 9, size: 10.5);
    const fromCorner = Offset(7, 0);
    const belowCorner = Offset(0, 9);
    final edges = InkMarks(canvas, weight: FontWeight.w400);
    for (final (side, (line, from, to)) in [
      (level, frame.topLeft + fromCorner, frame.topRight - fromCorner),
      (level, frame.bottomLeft + fromCorner, frame.bottomRight - fromCorner),
      (upright, frame.topLeft + belowCorner, frame.bottomLeft - belowCorner),
      (upright, frame.topRight + belowCorner, frame.bottomRight - belowCorner),
    ].indexed) {
      edges.strikeLine(line, from, to, ink: ink, seed: seed + side);
    }
    edges.dispose();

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
  bool shouldRepaint(_FramePainter old) =>
      marks != old.marks ||
      ink != old.ink ||
      seed != old.seed ||
      patch != old.patch;
}
