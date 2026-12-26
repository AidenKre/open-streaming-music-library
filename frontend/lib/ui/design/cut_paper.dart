import 'package:flutter/widgets.dart';

import 'rough_cut.dart';

/// How a piece of paper is cut by hand: its edges wander up to `amplitude`
/// pixels off the line, picked by `seed`.
typedef PaperCut = ({int seed, double amplitude});

/// Paints paper in [color] as large as its box. It takes no press.
class CutPaperPainter extends CustomPainter {
  const CutPaperPainter({required this.color, required this.cut});

  final Color color;
  final PaperCut cut;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    cutRoughly(Offset.zero & size, seed: cut.seed, amplitude: cut.amplitude),
    Paint()..color = color,
  );

  @override
  bool shouldRepaint(CutPaperPainter old) =>
      color != old.color || cut != old.cut;

  @override
  bool hitTest(Offset position) => false;
}
