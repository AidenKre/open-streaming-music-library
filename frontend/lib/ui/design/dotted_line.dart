import 'package:flutter/widgets.dart';

import 'ink_marks.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// Dots in [ink] along the top of 14 pixels of room, from its left to its right
/// edge.
class DottedLine extends StatelessWidget {
  const DottedLine({super.key, required this.ink});

  final Color ink;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(double.infinity, 14),
    painter: _DotsPainter(ink),
  );
}

class _DotsPainter extends CustomPainter {
  const _DotsPainter(this.ink);

  final Color ink;

  @override
  void paint(Canvas canvas, Size size) =>
      InkMarks.kept(canvas, weight: FontWeight.w600)
        ..strikeLine(
          const MarkLine('.', gap: 6, size: 10),
          Offset.zero,
          size.topRight(Offset.zero),
          ink: ink,
          seed: 0,
        )
        ..dispose();

  @override
  bool shouldRepaint(_DotsPainter old) => ink != old.ink;
}
