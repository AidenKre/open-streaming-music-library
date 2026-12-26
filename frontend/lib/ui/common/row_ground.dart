import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rough_cut.dart';

/// How strongly a row stands out from the page.
enum RowEmphasis {
  none(0),

  /// For the row under the pointer.
  faint(0.6),

  /// For a row that is picked or playing, or whose switch is on and changes the
  /// whole app.
  full(1);

  const RowEmphasis(this._opacity);

  final double _opacity;
}

/// A strip of paper under a row, cut by hand. It takes no room.
class RowGround extends StatelessWidget {
  const RowGround({
    super.key,
    required this.emphasis,
    this.insets = EdgeInsets.zero,
    required this.seed,
    required this.child,
  });

  final RowEmphasis emphasis;

  /// How far the paper stays inside [child].
  final EdgeInsets insets;

  /// Picks how the edges of the paper wander, so that rows are not cut alike.
  final int seed;

  final Widget child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _GroundPainter(
      paper: context.osml
          .color(.selection)
          .withValues(alpha: emphasis._opacity),
      insets: insets,
      seed: seed,
    ),
    child: child,
  );
}

class _GroundPainter extends CustomPainter {
  const _GroundPainter({
    required this.paper,
    required this.insets,
    required this.seed,
  });

  final Color paper;
  final EdgeInsets insets;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) {
    if (paper.a == 0) return;
    canvas.drawPath(
      cutRoughly(
        insets.deflateRect(Offset.zero & size),
        seed: seed,
        amplitude: 1.4,
      ),
      Paint()..color = paper,
    );
  }

  @override
  bool shouldRepaint(_GroundPainter old) =>
      paper != old.paper || insets != old.insets || seed != old.seed;
}
