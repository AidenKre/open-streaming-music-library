import 'package:flutter/widgets.dart';

import 'tokens.dart';

enum _Held { cover, sheet }

/// Strips of see-through tape over the edge of [child], which they hold.
///
/// They reach past the child and take no room and no press: it is laid out and
/// pressed as without them.
class Tape extends StatelessWidget {
  /// One strip over the middle of the top edge, 40% as long as the cover is
  /// wide and at most 64 pixels.
  const Tape.onCover({
    super.key,
    this.ink = OsmlColor.secondInk,
    this.seed = 0,
    required this.child,
  }) : _held = _Held.cover;

  /// A strip of 70 pixels across each of the two upper corners.
  const Tape.onSheet({
    super.key,
    this.ink = OsmlColor.secondInk,
    required this.child,
  }) : seed = 0,
       _held = _Held.sheet;

  final OsmlColor ink;

  /// Moves and turns the strip of a cover a little, so that covers in a row
  /// are not taped alike.
  final int seed;

  final Widget child;
  final _Held _held;

  @override
  Widget build(BuildContext context) => switch (_held) {
    .cover => throw UnimplementedError(),
    .sheet => throw UnimplementedError(),
  };
}
