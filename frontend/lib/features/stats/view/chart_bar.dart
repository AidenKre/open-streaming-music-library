import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/rough_cut.dart';
import 'package:frontend/ui/design/under_print.dart';

/// One bar of a chart, as large as its box: roughly cut in the first ink, with
/// a hatched print in the second ink moved by [slip]. That of a time without a
/// listen is dim and has no such print.
class ChartBar extends StatelessWidget {
  const ChartBar({
    super.key,
    required this.isEmpty,
    required this.slip,
    required this.seed,
  });

  final bool isEmpty;
  final Offset slip;

  /// Picks how the edges wander.
  final int seed;

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _BarPainter(
      ink: isEmpty
          ? context.osml.color(.textMuted).withValues(alpha: 0.55)
          : context.osml.color(.firstInk),
      hatchInk: isEmpty
          ? null
          : context.osml.color(.secondInk).withValues(alpha: 0.7),
      slip: slip,
      seed: seed,
    ),
    child: const SizedBox.expand(),
  );
}

class _BarPainter extends CustomPainter {
  const _BarPainter({
    required this.ink,
    required this.hatchInk,
    required this.slip,
    required this.seed,
  });

  final Color ink;
  final Color? hatchInk;
  final Offset slip;
  final int seed;

  @override
  void paint(Canvas canvas, Size size) {
    final bar = Offset.zero & size;
    if (hatchInk case final hatchInk?) {
      paintHatchUnder(canvas, bar, slip: slip, ink: hatchInk);
    }
    canvas.drawPath(
      cutRoughly(bar, seed: seed, amplitude: hatchInk == null ? 0.2 : 0.6),
      Paint()..color = ink,
    );
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      ink != old.ink ||
      hatchInk != old.hatchInk ||
      slip != old.slip ||
      seed != old.seed;
}
