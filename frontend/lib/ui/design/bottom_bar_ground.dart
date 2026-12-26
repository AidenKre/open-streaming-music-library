import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'osml_theme.dart';
import 'rough_cut.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// The paper under a bar that ends at the bottom of the window or at the next
/// bar, torn along its top. The tear reaches past the top of [child]
/// by up to [edgeRoom], and what lies behind the bar shows through above it.
class BottomBarGround extends StatelessWidget {
  const BottomBarGround({super.key, required this.child});

  /// As high as the tear and the marks along it reach above the top of [child].
  /// The marks reach furthest, by half their size.
  static const edgeRoom = SizedBox(height: 5);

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

/// A bar in the bottom slot of a compact page: [child] on a [BottomBarGround],
/// with the page behind it filled.
class BottomSlotBar extends StatelessWidget {
  const BottomSlotBar({super.key, required this.bottom, required this.child});

  /// The room below [child].
  final double bottom;
  final Widget child;

  /// Between the top of the bar and its paper.
  static const _abovePaper = 9.0;

  /// The room above [child] and at its sides.
  static const _around = 16.0;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.osml.color(.background),
    child: Padding(
      padding: const EdgeInsets.only(top: _abovePaper),
      child: BottomBarGround(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            _around,
            _around - _abovePaper,
            _around,
            bottom,
          ),
          child: child,
        ),
      ),
    ),
  );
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
      ..drawRect(Offset.zero & size, Paint()..color = behind)
      ..drawPath(
        // It reaches 8 pixels past the bar at the sides and at the bottom,
        // where the window ends or the next bar is drawn over it.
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
