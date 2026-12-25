import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'osml_theme.dart';
import 'paper_grain.dart';
import 'rough_cut.dart';
import 'typed_frame.dart';
import 'under_print.dart';

// The measures here are from the approved drawing: see tokens.dart.

enum _Look { loose, doubleLined, fromBottom, failure }

/// A sheet of paper under [child] that lies over the page, cut along the sides,
/// with a hatched print behind it, in the first ink unless it says otherwise.
///
/// What reaches past [child] takes no room. A press on an empty part of the
/// paper does not reach what is behind it.
class TornSheet extends StatelessWidget {
  /// Torn along the top and the bottom, over a soft shadow that is weaker in
  /// the light theme. The print shows 7 pixels past its right and its bottom
  /// edge.
  const TornSheet({super.key, required this.child}) : _look = _Look.loose;

  /// As [TornSheet.new], with two frames typed inside its edge: 8 pixels from
  /// it one of '=' and '|' in [OsmlColor.borderStrong], and 12 pixels from it
  /// one of '-' and ':' in [OsmlColor.border]. The print shows 10 pixels past
  /// the right and the bottom edge, and behind it a second one, of '\' in the
  /// second ink, 16 pixels.
  const TornSheet.doubleLined({super.key, required this.child})
    : _look = _Look.doubleLined;

  /// Torn along the top only, for a sheet that stands on the bottom of the
  /// page. It has no soft shadow, the print shows 5 pixels past its right and
  /// its top edge, and the paper has a [PaperGrain].
  const TornSheet.fromBottom({super.key, required this.child})
    : _look = _Look.fromBottom;

  /// Torn along the bottom only, for a card in the page that says what failed.
  /// It has no soft shadow. The print, of 'x' in [OsmlColor.error], shows 7
  /// pixels past its right and its bottom edge.
  const TornSheet.failure({super.key, required this.child})
    : _look = _Look.failure;

  final Widget child;
  final _Look _look;

  /// The room at the top of a sheet that its torn edge and the marks along it
  /// reach into. Content that scrolls begins below it.
  static const edgeRoom = SizedBox(height: 8);

  /// The [edgeRoom] of a [TornSheet.doubleLined], down to below the marks of
  /// its inner frame.
  static final linedEdgeRoom = SizedBox(
    height: _innerFrame + frameMarksReach.top,
  );

  /// The room inside each side of a [TornSheet.doubleLined] that its frames
  /// take. Content that scrolls stays between the two.
  static const linedSideRoom = EdgeInsets.symmetric(
    horizontal: _innerFrame + 1,
  );

  /// The room beside a [TornSheet.doubleLined] that the prints behind it reach
  /// into.
  static const linedPrintRoom = EdgeInsets.only(right: 16);

  /// How far inside the edge of a [TornSheet.doubleLined] its inner frame is.
  static const _innerFrame = 12.0;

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
        look: _look,
        paper: color(.panelAlt),
        edgeInk: color(.borderStrong),
        innerLineInk: color(.border),
        hatchInk: color(_look == .failure ? .error : .firstInk),
        furtherInk: color(.secondInk),
        shadow: color(.shadow),
      ),
      child: _look == .fromBottom ? PaperGrain(child: child) : child,
    );
  }
}

class _SheetPainter extends CustomPainter {
  const _SheetPainter({
    required this.look,
    required this.paper,
    required this.edgeInk,
    required this.innerLineInk,
    required this.hatchInk,
    required this.furtherInk,
    required this.shadow,
  });

  final _Look look;
  final Color paper;
  final Color edgeInk;
  final Color innerLineInk;
  final Color hatchInk;
  final Color furtherInk;
  final Color shadow;

  @override
  void paint(Canvas canvas, Size size) {
    final sheet = Offset.zero & size;
    switch (look) {
      case .loose:
        paintUnderSheet(
          canvas,
          sheet,
          lift: (drop: 10, blur: 28, slip: 7),
          shadow: shadow,
          hatchInk: hatchInk.withValues(alpha: 0.55),
        );
      case .doubleLined:
        paintUnderSheet(
          canvas,
          sheet,
          lift: (drop: 10, blur: 28, slip: 10),
          shadow: shadow,
          hatchInk: hatchInk.withValues(alpha: 0.55),
          furtherPrint: (
            slip: TornSheet.linedPrintRoom.right,
            ink: furtherInk.withValues(alpha: 0.45),
          ),
        );
      case .fromBottom:
        paintHatchUnder(
          canvas,
          sheet,
          slip: const Offset(5, -5),
          ink: hatchInk.withValues(alpha: 0.5),
        );
      case .failure:
        paintHatchUnder(
          canvas,
          sheet,
          slip: const Offset(7, 7),
          ink: hatchInk.withValues(alpha: 0.55),
          character: 'x',
        );
    }
    canvas.drawPath(
      cutRoughly(
        sheet,
        seed: look == .fromBottom ? 47 : 17,
        amplitude: 1.2,
        tornTop: look == .failure ? null : TornSheet._tornTop,
        tornBottom: look == .fromBottom ? null : 3.6,
      ),
      Paint()..color = paper,
    );
    if (look == .doubleLined) _paintLines(canvas, sheet);
    _paintTornEdges(canvas, sheet);
  }

  void _paintLines(Canvas canvas, Rect sheet) {
    paintFrame(
      canvas,
      sheet.deflate(8),
      marks: .closed,
      ink: edgeInk,
      seed: 27,
    );
    paintFrame(
      canvas,
      sheet.deflate(TornSheet._innerFrame),
      marks: .closedThinly,
      ink: innerLineInk,
      seed: 28,
    );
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

    if (look != .failure) {
      strike(
        "^.'`,~v-",
        sheet.topLeft + const Offset(4, TornSheet._marksBelowTop),
        sheet.topRight + const Offset(-4, TornSheet._marksBelowTop),
        18,
      );
    }
    if (look != .fromBottom) {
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
      look != old.look ||
      paper != old.paper ||
      edgeInk != old.edgeInk ||
      innerLineInk != old.innerLineInk ||
      hatchInk != old.hatchInk ||
      furtherInk != old.furtherInk ||
      shadow != old.shadow;
}
