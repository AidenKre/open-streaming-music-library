import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/tape.dart';

import 'cover.dart';
import 'crop_marks.dart';

/// The place of a cover that is not there, [size] pixels wide and high: a
/// [CoverPlaceholder] without its words, with crop marks. Where it [isTaped], a
/// strip of tape holds it, a little crooked.
class CrossedCoverPlace extends StatelessWidget {
  const CrossedCoverPlace({super.key, required this.size, this.isTaped = true});

  final double size;
  final bool isTaped;

  @override
  Widget build(BuildContext context) {
    final place = CropMarks(
      outside: 5,
      child: SizedBox.square(
        dimension: size,
        child: const CoverPlaceholder(seed: 1, saysSo: false),
      ),
    );
    if (!isTaped) return place;
    return Transform.rotate(
      angle: -0.035,
      child: Tape.onEmptyPlace(child: place),
    );
  }
}
