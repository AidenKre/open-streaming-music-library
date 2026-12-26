import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/osml_theme.dart';

/// A glint that crosses the progress line [child] from the left once in 2 s.
/// Where motion is not allowed there is none.
class ProgressGlint extends StatelessWidget {
  const ProgressGlint({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      child,
      Positioned.fill(
        child: IgnorePointer(
          child: MotionClock(
            builder: (context, time) => RepaintBoundary(
              child: CustomPaint(
                painter: _GlintPainter(
                  time,
                  ink: context.osml.color(.text).withValues(alpha: 0.6),
                ),
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

class _GlintPainter extends CustomPainter {
  const _GlintPainter(this.time, {required this.ink}) : super(repaint: time);

  final ValueListenable<Duration> time;
  final Color ink;

  static const _crossing = Duration(seconds: 2);

  @override
  void paint(Canvas canvas, Size size) {
    final length = math.min(160.0, 0.4 * size.width);
    final crossed = time.value.inMicroseconds / _crossing.inMicroseconds % 1.0;
    final end = crossed * (size.width + length);
    final left = math.max(0.0, end - length);
    final right = math.min(size.width, end);
    // Two marks at least, for one alone would jump.
    if (right - left <= 12) return;
    InkMarks.kept(canvas, weight: FontWeight.w700)
      ..strikeLine(
        const MarkLine('-=', gap: 8, size: 12),
        Offset(left, size.height / 2),
        Offset(right, size.height / 2),
        ink: ink,
        seed: 1,
      )
      ..dispose();
  }

  @override
  bool shouldRepaint(_GlintPainter old) => time != old.time || ink != old.ink;
}
