import 'package:flutter/widgets.dart';

import 'cut_paper.dart';
import 'osml_theme.dart';
import 'tokens.dart';
import 'typed_frame.dart';
import 'under_print.dart';

/// A small cut paper in [OsmlColor.panelAlt] under [child] that lies over the
/// page: in a typed frame, over a soft shadow and a hatched print in the first
/// ink out of register.
///
/// What reaches past [child] takes no room. A press on an empty part of the
/// paper does not reach what is behind it.
class LoosePaper extends StatelessWidget {
  const LoosePaper({
    super.key,
    required this.lift,
    this.marks = FrameMarks.plain,
    required this.frameInk,
    required this.seed,
    required this.child,
  });

  final SheetLift lift;
  final FrameMarks marks;
  final Color frameInk;

  /// Picks how the paper is cut and the marks of its frame.
  final int seed;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final color = context.osml.color;
    return CustomPaint(
      painter: _UnderPrintPainter(
        lift: lift,
        shadow: color(.shadow),
        hatchInk: color(.firstInk).withValues(alpha: 0.5),
      ),
      child: CustomPaint(
        painter: CutPaperPainter(
          color: color(.panelAlt),
          cut: (seed: seed, amplitude: 1),
        ),
        foregroundPainter: FramePainter(
          marks: marks,
          ink: frameInk,
          seed: seed + 1,
        ),
        child: child,
      ),
    );
  }
}

class _UnderPrintPainter extends CustomPainter {
  const _UnderPrintPainter({
    required this.lift,
    required this.shadow,
    required this.hatchInk,
  });

  final SheetLift lift;
  final Color shadow;
  final Color hatchInk;

  @override
  void paint(Canvas canvas, Size size) => paintUnderSheet(
    canvas,
    Offset.zero & size,
    lift: lift,
    shadow: shadow,
    hatchInk: hatchInk,
  );

  @override
  bool shouldRepaint(_UnderPrintPainter old) =>
      lift != old.lift || shadow != old.shadow || hatchInk != old.hatchInk;
}
