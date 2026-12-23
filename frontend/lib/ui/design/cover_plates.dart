import 'package:flutter/widgets.dart';

/// Two halftone plates printed under the cover [child]: one in the second
/// plate ink to the lower left, one in the first to the lower right.
///
/// The cover is laid out and pressed as without them. They reach past it by
/// about an eleventh of its width, are not clipped, and take no room and no
/// press.
///
/// Each plate is printed once into an image, or into a few of them, at most
/// eight, for one that moves; a [phase] picks and moves these and prints
/// nothing anew. Equal plates share the images, and these are disposed when
/// the last plate goes or changes.
class CoverPlates extends StatelessWidget {
  const CoverPlates({
    super.key,
    this.seed = 0,
    this.phase,
    required this.child,
  });

  /// Another seed prints other characters.
  final int seed;

  /// The place in the loop, from 0 to 1, where 1 looks as 0 does: bands of
  /// heavier type run outward from the cover, and the plates slide a few
  /// pixels. A loop is drawn for 10 seconds and holds five bands. Null for
  /// plates that stand still, without bands.
  final double? phase;

  final Widget child;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
