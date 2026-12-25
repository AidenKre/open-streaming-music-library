import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/tape.dart';

import 'cover.dart';
import 'crop_marks.dart';

/// The place of a cover that is not there, [size] pixels wide and high: a
/// [CoverPlaceholder] without its words, with tape and crop marks, and pasted a
/// little crooked.
class CrossedCoverPlace extends StatelessWidget {
  const CrossedCoverPlace({super.key, required this.size});

  final double size;

  @override
  Widget build(BuildContext context) => Transform.rotate(
    angle: -0.035,
    child: Tape.onEmptyPlace(
      child: CropMarks(
        outside: 5,
        child: SizedBox.square(
          dimension: size,
          child: const CoverPlaceholder(seed: 1, saysSo: false),
        ),
      ),
    ),
  );
}
