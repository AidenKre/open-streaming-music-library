import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'osml_theme.dart';
import 'tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// A line typed from the left to the right edge of the room it is given, with
/// a mark missing here and there. It is 12 pixels high, the line in the middle.
/// A press on it reaches what is behind.
class Rule extends StatelessWidget {
  const Rule({super.key, this.color = OsmlColor.border, this.seed = 0});

  final OsmlColor color;

  /// Picks the marks of the line and the missing ones, so that rules in a list
  /// are not broken alike.
  final int seed;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size(double.infinity, 12),
    painter: _RulePainter(ink: context.osml.color(color), seed: seed),
  );
}

class _RulePainter extends CustomPainter {
  const _RulePainter({required this.ink, required this.seed});

  final Color ink;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) =>
      InkMarks.kept(canvas, weight: FontWeight.w400)
        ..strikeLine(
          const MarkLine(
            '--------=---~--_-',
            gap: 6,
            size: 10.5,
            missing: 0.05,
            offLine: 0.4,
          ),
          size.centerLeft(Offset.zero),
          size.centerRight(Offset.zero),
          ink: ink,
          seed: seed,
        )
        ..dispose();

  @override
  bool hitTest(Offset position) => false;

  @override
  bool shouldRepaint(_RulePainter old) => ink != old.ink || seed != old.seed;
}
