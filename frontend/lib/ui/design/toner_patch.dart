import 'package:flutter/widgets.dart';

/// Decoration for bare ground, such as beside a title: a halftone in both
/// plate inks, out of register, that thins out from its middle.
///
/// It fills the box it is given. The two prints stand and move a few pixels
/// past it, not clipped. It takes no press, and a screen reader skips it.
///
/// Each ink is printed once into an image, which a [phase] only moves. Equal
/// patches share the images, and these are disposed when the last patch goes
/// or changes.
class TonerPatch extends StatelessWidget {
  /// A round patch that ends at the sides of the box.
  const TonerPatch({super.key, this.seed = 0, this.phase}) : corner = null;

  /// The quarter of a patch, fullest in [corner] of the box.
  const TonerPatch.corner(
    Alignment this.corner, {
    super.key,
    this.seed = 0,
    this.phase,
  });

  /// The corner a quarter patch thins out from; null for a round one.
  final Alignment? corner;

  /// Another seed prints other characters.
  final int seed;

  /// The place in the loop in which the two prints slide over each other, from
  /// 0 to 1, where 1 looks as 0 does. A loop is drawn for 10 seconds. Null, for
  /// a patch that stands still, looks as 0 does.
  final double? phase;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
