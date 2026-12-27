import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

/// Three typed bars that mark what is playing and rise and fall, 16 pixels wide
/// and 24 high. They stand still where [OsmlMotion] does not allow motion, and
/// grow with the text. A screen reader does not find them.
class PlayingBars extends StatelessWidget {
  const PlayingBars({super.key});

  static double widthAt(BuildContext context) => 16 * textScaleOf(context);

  static double heightAt(BuildContext context) => 24 * textScaleOf(context);

  @override
  Widget build(BuildContext context) {
    final scale = textScaleOf(context);
    return RepaintBoundary(
      child: MotionClock(
        builder: (context, time) => CustomPaint(
          size: Size(widthAt(context), heightAt(context)),
          painter: _BarsPainter(
            time: time,
            ink: context.osml.color(.firstInk),
            scale: scale,
          ),
        ),
      ),
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter({required this.time, required this.ink, required this.scale})
    : super(repaint: time);

  final ValueListenable<Duration> time;
  final Color ink;
  final double scale;

  /// The bars change in steps, of which so many are one round.
  static const _step = Duration(milliseconds: 250);
  static const _steps = 8;

  @override
  void paint(Canvas canvas, Size size) {
    final step = time.value.inMicroseconds ~/ _step.inMicroseconds % _steps;
    final turn = 2 * math.pi * step / _steps;
    final marks = InkMarks.kept(canvas, weight: FontWeight.w800);
    for (var bar = 0; bar < 3; bar++) {
      final wave = math.sin(turn * (bar + 1) + bar * 2.1);
      final top = (1.5 + 1.5 * wave).round();
      for (var mark = 0; mark <= top; mark++) {
        marks.strike(
          mark == top ? "'" : '|',
          Offset(3 + 5.0 * bar, 18 - 4.0 * mark) * scale,
          10 * scale,
          ink,
        );
      }
    }
    marks.dispose();
  }

  @override
  bool shouldRepaint(_BarsPainter old) =>
      time != old.time || ink != old.ink || scale != old.scale;
}
