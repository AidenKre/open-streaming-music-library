import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// A frame typed along the four edges of [child], with a '+' on each corner.
///
/// The marks stand on the edges, half of each outside. The frame takes no room
/// and no press: [child] is laid out and pressed as without it.
class Box extends StatelessWidget {
  const Box({
    super.key,
    this.color = OsmlColor.borderStrong,
    this.filled = false,
    this.seed = 0,
    required this.child,
  });

  /// What the frame is typed in.
  final OsmlColor color;

  /// Whether paper in [OsmlColor.panel] lies under [child]; without it what is
  /// behind the box shows.
  final bool filled;

  /// Picks the marks of the frame, so that boxes in a row are not typed alike.
  final int seed;

  final Widget child;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
