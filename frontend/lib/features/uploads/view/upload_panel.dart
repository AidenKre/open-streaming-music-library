import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/box.dart';
import 'package:frontend/ui/design/spaced_capitals.dart';
import 'package:frontend/ui/design/typed_frame.dart';

/// A framed paper beside or between the rows, headed by [title].
class UploadPanel extends StatelessWidget {
  const UploadPanel({
    super.key,
    required this.title,
    required this.isWide,
    required this.seed,
    this.corner,
    this.titleRoom = 0,
    required this.children,
  });

  final String title;
  final bool isWide;

  /// Picks how the paper is cut.
  final int seed;

  /// Stands at the upper right corner, beside the [title].
  final Widget? corner;

  /// Beyond the usual room above the [title].
  final double titleRoom;

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final side = isWide ? 20.0 : 16.0;
    final top = (isWide ? 20.0 : 14.0) + titleRoom;
    const bottom = 10.0;
    return Box(
      filled: true,
      marks: FrameMarks.broken,
      seed: seed,
      child: Stack(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(side, top, side, bottom),
            child: Column(
              mainAxisSize: .min,
              crossAxisAlignment: .stretch,
              children: [
                SpacedCapitals(title, ink: .secondInk),
                ...children,
              ],
            ),
          ),
          if (corner case final corner?)
            Positioned(
              top: isWide ? 8 : 2,
              right: isWide ? 16 : 10,
              child: corner,
            ),
        ],
      ),
    );
  }
}
