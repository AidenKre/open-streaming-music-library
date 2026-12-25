import 'package:flutter/widgets.dart';

/// The [tiles] side by side on one line, as high as the highest.
///
/// Each begins [step] after the one before, on the empty edge of that one where
/// it is wider. The first one begins [reach] before the left edge.
class PlayedLine extends StatelessWidget {
  const PlayedLine({
    super.key,
    required this.step,
    this.reach = 0,
    required this.tiles,
  });

  final double step;
  final double reach;
  final List<({double width, Widget child})> tiles;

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
                minWidth: tile.width,
                maxWidth: tile.width,
                // Tab goes through all of a tile before it goes to the next.
                child: FocusTraversalGroup(child: tile.child),
              ),
            ),
        ],
      ),
    ),
  );
}
