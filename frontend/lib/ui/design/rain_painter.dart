import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'rain_marks.dart';

/// Prints marks of rain in the two inks, those in its box only. It takes no
/// press.
abstract class RainPainter extends CustomPainter {
  RainPainter({
    required super.repaint,
    required this.inkCharacters,
    required this.firstInk,
    required this.secondInk,
    required this.background,
  });

  /// Kept by the widget, so that a character is laid out once for all frames.
  final InkCharacters inkCharacters;

  final Color firstInk;
  final Color secondInk;

  /// The colour of the page, from which the least ink is worked out, also for
  /// drips on a bar.
  final Color background;

  late final leastInk = LeastInk.on(
    background,
    firstInk: firstInk,
    secondInk: secondInk,
  );

  Iterable<RainMark> marksOn(Size size);

  @override
  void paint(Canvas canvas, Size size) {
    final box = Offset.zero & size;
    canvas
      ..save()
      ..clipRect(box);
    for (final mark in marksOn(size)) {
      if (!box.inflate(mark.size).contains(mark.center)) continue;
      inkCharacters.strike(
        canvas,
        mark.character,
        mark.center,
        mark.size,
        (mark.isFirstInk ? firstInk : secondInk).withValues(
          alpha: mark.opacity,
        ),
        weight: mark.weight,
        turn: mark.turn,
      );
    }
    canvas.restore();
  }

  @override
  bool? hitTest(Offset position) => false;

  @override
  bool shouldRepaint(covariant RainPainter oldDelegate) =>
      firstInk != oldDelegate.firstInk ||
      secondInk != oldDelegate.secondInk ||
      background != oldDelegate.background;
}
