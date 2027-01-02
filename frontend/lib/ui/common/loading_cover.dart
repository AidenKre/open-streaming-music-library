import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/shimmer.dart';
import 'package:frontend/ui/design/tape.dart';

import 'crop_marks.dart';

/// The place of a cover that loads, [size] pixels wide, with the lines for its
/// names below it. Tape and crop marks reach past it. A screen reader skips it.
class LoadingCover extends StatelessWidget {
  const LoadingCover({super.key, required this.size, required this.seed});

  final double size;

  /// The number of the cover in its row.
  final int seed;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    child: Column(
      children: [
        Tape.onLoadingCover(
          ink: .borderStrong,
          seed: seed,
          child: CropMarks(
            outside: 3,
            child: SizedBox.square(
              dimension: size,
              child: CoverShimmer(seed: seed),
            ),
          ),
        ),
        const SizedBox(height: 13),
        NameShimmer(seed: seed),
      ],
    ),
  );
}
