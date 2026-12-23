import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rough_cut.dart';

/// The paper under a bar at the bottom of the window, torn along its top. The
/// tear reaches a few pixels past the top of [child].
class BottomBarGround extends StatelessWidget {
  const BottomBarGround({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final color = context.osml.color;
    return CustomPaint(
      painter: _BottomBarGroundPainter(
        behind: color(.background),
        paper: color(.panel),
        edgeInk: color(.borderStrong),
      ),
      child: child,
    );
  }
}

class _BottomBarGroundPainter extends CustomPainter {
  const _BottomBarGroundPainter({
    required this.behind,
    required this.paper,
    required this.edgeInk,
  });

  final Color behind;
  final Color paper;
  final Color edgeInk;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas
      ..drawRect(
        Rect.fromLTRB(0, -5, size.width, size.height),
        Paint()..color = behind,
      )
      ..drawPath(
        // Its other edges are outside the window.
        cutRoughly(
          Rect.fromLTRB(-8, 0, size.width + 8, size.height + 8),
          seed: 35,
          amplitude: 1.1,
          tornTop: 3,
        ),
        Paint()..color = paper,
      );
    InkMarks(canvas, weight: FontWeight.w400)
      ..strikeLine(
        const MarkLine("^.'`,~v-_", gap: 6, size: 9.5, missing: 0.25),
        const Offset(4, 0),
        Offset(size.width - 4, 0),
        ink: edgeInk,
        seed: 36,
      )
      ..dispose();
  }

  @override
  bool shouldRepaint(_BottomBarGroundPainter old) =>
      behind != old.behind || paper != old.paper || edgeInk != old.edgeInk;
}
