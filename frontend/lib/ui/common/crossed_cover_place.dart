import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/ink_marks.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tape.dart';
import 'package:frontend/ui/design/typed_frame.dart';

import 'crop_marks.dart';

/// The place of a cover that is not there: a square typed frame with sides of
/// [size] pixels, crossed from corner to corner, with tape and crop marks, and
/// pasted a little crooked.
class CrossedCoverPlace extends StatelessWidget {
  const CrossedCoverPlace({super.key, required this.size});

  final double size;

  @override
  Widget build(BuildContext context) => Transform.rotate(
    angle: -0.035,
    child: Tape.onCover(
      // Puts the strip almost in the middle.
      seed: 101,
      child: CropMarks(
        outside: 5,
        child: CustomPaint(
          size: Size.square(size),
          painter: _CrossPainter(
            context.osml.color(.borderStrong).withValues(alpha: 0.7),
          ),
        ),
      ),
    ),
  );
}

class _CrossPainter extends CustomPainter {
  const _CrossPainter(this.ink);

  final Color ink;

  @override
  void paint(Canvas canvas, Size size) {
    final place = Offset.zero & size;
    paintFrame(canvas, place, marks: .loading, ink: ink, seed: 1);

    final ends = place.deflate(9);
    InkMarks(canvas, weight: FontWeight.w400)
      ..strikeLine(
        const MarkLine(r'\', gap: 10, size: 11, missing: 0.08),
        ends.topLeft,
        ends.bottomRight,
        ink: ink,
        seed: 1,
      )
      ..strikeLine(
        const MarkLine('/', gap: 10, size: 11, missing: 0.08),
        ends.bottomLeft,
        ends.topRight,
        ink: ink,
        seed: 2,
      )
      ..dispose();
  }

  @override
  bool shouldRepaint(_CrossPainter old) => ink != old.ink;
}
