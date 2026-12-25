import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// How many covers stand on one line, how wide each is and how far the next
/// one begins after it.
@immutable
class CoverLine {
  const CoverLine({
    required this.count,
    required this.cover,
    required this.step,
  });

  /// As many as fill the [room], each at least [least] wide and the [gap]
  /// apart, but no fewer than [fewest] and no more than [most]. In more room
  /// than covers of [widest] need, they stand further apart.
  factory CoverLine.filling(
    double room, {
    required double least,
    required double gap,
    int fewest = 1,
    int? most,
    double widest = double.infinity,
  }) {
    final fitting = math.max(fewest, (room + gap) ~/ (least + gap));
    final count = most == null ? fitting : math.min(fitting, most);
    // A window may have no width yet.
    final step = math.max(gap, (room + gap) / count);
    return CoverLine(
      count: count,
      cover: math.min(widest, step - gap),
      step: step,
    );
  }

  /// As many of the width [cover] as the [room] has, one at least.
  factory CoverLine.fixed(
    double room, {
    required double cover,
    required double step,
  }) => CoverLine(
    count: math.max(1, (room + step - cover) ~/ step),
    cover: cover,
    step: step,
  );

  final int count;
  final double cover;
  final double step;
}

/// The [tiles] side by side on one line, as high as the highest.
///
/// Each is [tileWidth] wide and the next one begins [step] after it, on the
/// empty edge of the one before where that is wider. The first one begins
/// [reach] before the left edge.
class PlayedLine extends StatelessWidget {
  const PlayedLine({
    super.key,
    required this.tileWidth,
    required this.step,
    this.reach = 0,
    required this.tiles,
  });

  final double tileWidth;
  final double step;
  final double reach;
  final List<Widget> tiles;

  @override
  Widget build(BuildContext context) => Transform.translate(
    offset: Offset(-reach, 0),
    child: OverflowBox(
      fit: .deferToChild,
      alignment: .topLeft,
      maxWidth: double.infinity,
      child: Row(
        mainAxisSize: .min,
        crossAxisAlignment: .start,
        children: [
          for (final tile in tiles)
            SizedBox(
              width: step,
              child: OverflowBox(
                fit: .deferToChild,
                alignment: .topLeft,
                minWidth: tileWidth,
                maxWidth: tileWidth,
                // Tab goes through all of a tile before it goes to the next.
                child: FocusTraversalGroup(child: tile),
              ),
            ),
        ],
      ),
    ),
  );
}
