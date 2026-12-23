import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'osml_theme.dart';
import 'rough_cut.dart';

/// A sheet of paper under [child] that lies over the page: torn along the top
/// and the bottom, cut along the sides, over a soft shadow that is weaker in
/// the light theme.
///
/// A hatched print in the first ink shows 7 pixels past its right and its
/// bottom edge. What reaches past [child] takes no room. A press on an empty
/// part of the paper does not reach what is behind it.
class TornSheet extends StatelessWidget {
  const TornSheet({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final color = context.osml.color;
    return CustomPaint(
      painter: _SheetPainter(
        paper: color(.panelAlt),
        edgeInk: color(.borderStrong),
        hatchInk: color(.firstInk).withValues(alpha: 0.55),
        shadow: color(.shadow),
      ),
      child: child,
    );
  }
}

class _SheetPainter extends CustomPainter {
  const _SheetPainter({
    required this.paper,
    required this.edgeInk,
    required this.hatchInk,
    required this.shadow,
  });

  final Color paper;
  final Color edgeInk;
  final Color hatchInk;
  final Color shadow;

  @override
  void paint(Canvas canvas, Size size) {
    final sheet = Offset.zero & size;
    canvas.drawRect(
      sheet.inflate(4).translate(0, 10),
      Paint()
        ..color = shadow
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 28),
    );
    _paintHatch(canvas, sheet);
    canvas.drawPath(
      cutRoughly(
        sheet,
        seed: 17,
        amplitude: 1.2,
        tornTop: 3.2,
        tornBottom: 3.6,
      ),
      Paint()..color = paper,
    );
    _paintTornEdges(canvas, sheet);
  }

  void _paintHatch(Canvas canvas, Rect sheet) {
    final print = sheet.translate(7, 7);
    canvas
      ..save()
      ..clipRect(print);
    InkMarks(canvas, weight: FontWeight.w700)
      ..strikeScreen(
        '/',
        // Down to the row whose marks only reach into the print.
        Rect.fromLTRB(print.left, print.top + 2, print.right, print.bottom + 9),
        ink: hatchInk,
        // A mark this far inside the sheet lies wholly under the paper.
        hidden: sheet.deflate(12),
      )
      ..dispose();
    canvas.restore();
  }

  void _paintTornEdges(Canvas canvas, Rect sheet) {
    final marks = InkMarks(canvas, weight: FontWeight.w400);
    for (final (characters, from, to, seed) in [
      (
        "^.'`,~v-",
        sheet.topLeft + const Offset(4, 1),
        sheet.topRight + const Offset(-4, 1),
        18,
      ),
      (
        "v.,_~'^-",
        sheet.bottomLeft + const Offset(4, -2),
        sheet.bottomRight + const Offset(-4, -2),
        19,
      ),
    ]) {
      marks.strikeLine(
        MarkLine(characters, gap: 6, size: 9.5, missing: 0.2),
        from,
        to,
        ink: edgeInk,
        seed: seed,
      );
    }
    marks.dispose();
  }

  @override
  bool shouldRepaint(_SheetPainter old) =>
      paper != old.paper ||
      edgeInk != old.edgeInk ||
      hatchInk != old.hatchInk ||
      shadow != old.shadow;
}
