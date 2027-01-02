import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'osml_theme.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The line at which a slip of paper is cut off: scissors, and dashes to the
/// right edge of the room it is given. It is 12 pixels high, the line in the
/// middle. A press on it reaches what is behind.
class CutLine extends StatelessWidget {
  const CutLine({super.key});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(double.infinity, 12),
    painter: _CutLinePainter(ink: context.osml.color(.textMuted)),
  );
}

class _CutLinePainter extends CustomPainter {
  const _CutLinePainter({required this.ink});

  final Color ink;

  static const _beforeDashes = 26.0;

  @override
  void paint(Canvas canvas, Size size) {
    final left = size.centerLeft(Offset.zero);
    InkMarks.kept(canvas, weight: FontWeight.w600)
      ..strike('8', left + const Offset(4, 0), 13, ink)
      ..strike('<', left + const Offset(12, 0), 13, ink)
      ..dispose();
    InkMarks.kept(canvas, weight: FontWeight.w400)
      ..strikeLine(
        const MarkLine('- ', gap: 6, size: 11, inTurn: true),
        left + const Offset(_beforeDashes, 0),
        size.centerRight(Offset.zero),
        ink: ink,
        seed: 0,
      )
      ..dispose();
  }

  @override
  bool? hitTest(Offset position) => false;

  @override
  bool shouldRepaint(_CutLinePainter old) => ink != old.ink;
}
