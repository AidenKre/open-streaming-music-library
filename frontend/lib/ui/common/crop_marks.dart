import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// A printer's crop marks beside each corner of [child], the place of a cover.
/// They take no room.
class CropMarks extends StatelessWidget {
  const CropMarks({super.key, required this.outside, required this.child});

  /// How far outside [child] the edges are that the marks stand for.
  final double outside;

  final Widget child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    foregroundPainter: _CropMarksPainter(
      outside: outside,
      ink: context.osml.color(.borderStrong),
    ),
    child: child,
  );
}

class _CropMarksPainter extends CustomPainter {
  const _CropMarksPainter({required this.outside, required this.ink});

  final double outside;
  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final marks = InkMarks.kept(canvas, weight: FontWeight.w500);
    final edges = (Offset.zero & size).inflate(outside);
    for (final (x, side) in [(edges.left, -1), (edges.right, 1)]) {
      for (final (y, end) in [(edges.top, -1), (edges.bottom, 1)]) {
        marks
          ..strike('-', Offset(x + 9 * side, y), 11, ink)
          ..strike('|', Offset(x, y + 10 * end), 11, ink);
      }
    }
    marks.dispose();
  }

  @override
  bool shouldRepaint(_CropMarksPainter old) =>
      outside != old.outside || ink != old.ink;

  @override
  bool hitTest(Offset position) => false;
}
