import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'osml_theme.dart';
import 'paper_grain.dart';
import 'rough_cut.dart';

/// A sheet of paper under [child] that lies over the page, cut along the sides,
/// with a hatched print in the first ink behind it.
///
/// What reaches past [child] takes no room. A press on an empty part of the
/// paper does not reach what is behind it.
class TornSheet extends StatelessWidget {
  /// Torn along the top and the bottom, over a soft shadow that is weaker in
  /// the light theme. The print shows 7 pixels past its right and its bottom
  /// edge.
  const TornSheet({super.key, required this.child}) : _fromBottom = false;

  /// Torn along the top only, for a sheet that stands on the bottom of the
  /// page. It has no soft shadow, the print shows 5 pixels past its right and
  /// its top edge, and the paper has a [PaperGrain].
  const TornSheet.fromBottom({super.key, required this.child})
    : _fromBottom = true;

  final Widget child;
  final bool _fromBottom;

  /// The room at the top of a sheet that its torn edge and the marks along it
  /// reach into. Content that scrolls begins below it.
  static const edgeRoom = SizedBox(height: 8);

  /// How far the paper is torn at its top, how large the marks along a torn
  /// edge are, and how far below the top edge their middle is. [edgeRoom]
  /// follows from these.
  static const _tornTop = 3.2;
  static const _markSize = 9.5;
  static const _marksBelowTop = 1.0;

  @override
  Widget build(BuildContext context) {
    final color = context.osml.color;
    return CustomPaint(
      painter: _SheetPainter(
        fromBottom: _fromBottom,
        paper: color(.panelAlt),
        edgeInk: color(.borderStrong),
        hatchInk: color(.firstInk),
        shadow: color(.shadow),
      ),
      child: _fromBottom ? PaperGrain(child: child) : child,
    );
  }
}

class _SheetPainter extends CustomPainter {
  const _SheetPainter({
    required this.fromBottom,
    required this.paper,
    required this.edgeInk,
    required this.hatchInk,
    required this.shadow,
  });

  final bool fromBottom;
  final Color paper;
  final Color edgeInk;
  final Color hatchInk;
  final Color shadow;

  @override
  void paint(Canvas canvas, Size size) {
    final sheet = Offset.zero & size;
    if (!fromBottom) _paintShadow(canvas, sheet);
    _paintHatch(canvas, sheet);
    canvas.drawPath(
      cutRoughly(
        sheet,
        seed: fromBottom ? 47 : 17,
        amplitude: 1.2,
        tornTop: TornSheet._tornTop,
        tornBottom: fromBottom ? null : 3.6,
      ),
      Paint()..color = paper,
    );
    _paintTornEdges(canvas, sheet);
  }

  void _paintShadow(Canvas canvas, Rect sheet) => canvas.drawRect(
    sheet.inflate(4).translate(0, 10),
    Paint()
      ..color = shadow
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 28),
  );

  void _paintHatch(Canvas canvas, Rect sheet) {
    final (shift, density) = fromBottom
        ? (const Offset(5, -5), 0.5)
        : (const Offset(7, 7), 0.55);
    final print = sheet.shift(shift);
    canvas
      ..save()
      ..clipRect(print);
    InkMarks(canvas, weight: FontWeight.w700)
      ..strikeScreen(
        '/',
        // Down to the row whose marks only reach into the print.
        Rect.fromLTRB(print.left, print.top + 2, print.right, print.bottom + 9),
        ink: hatchInk.withValues(alpha: density),
        // A mark this far inside the sheet lies wholly under the paper.
        hidden: sheet.deflate(12),
      )
      ..dispose();
    canvas.restore();
  }

  void _paintTornEdges(Canvas canvas, Rect sheet) {
    final marks = InkMarks(canvas, weight: FontWeight.w400);
    void strike(String characters, Offset from, Offset to, int seed) =>
        marks.strikeLine(
          MarkLine(characters, gap: 6, size: TornSheet._markSize, missing: 0.2),
          from,
          to,
          ink: edgeInk,
          seed: seed,
        );

    strike(
      "^.'`,~v-",
      sheet.topLeft + const Offset(4, TornSheet._marksBelowTop),
      sheet.topRight + const Offset(-4, TornSheet._marksBelowTop),
      18,
    );
    if (!fromBottom) {
      strike(
        "v.,_~'^-",
        sheet.bottomLeft + const Offset(4, -2),
        sheet.bottomRight + const Offset(-4, -2),
        19,
      );
    }
    marks.dispose();
  }

  @override
  bool shouldRepaint(_SheetPainter old) =>
      fromBottom != old.fromBottom ||
      paper != old.paper ||
      edgeInk != old.edgeInk ||
      hatchInk != old.hatchInk ||
      shadow != old.shadow;
}
