import 'package:flutter/widgets.dart';

/// The characters a [Smudge] is typed in, by the way their strokes lie.
enum SmudgeStrokes { level, slanted }

/// A faint patch of worn print in the colour of the text, for a page that has
/// little on it.
///
/// It is round and fills the shorter side of the box it is given, in the
/// middle. It takes no press, and a screen reader skips it.
///
/// It is printed once into an image, or into a few of them, at most eight, for
/// one that shimmers; a [phase] picks one and prints nothing anew. Equal
/// smudges share the images, and these are disposed when the last smudge goes
/// or changes.
class Smudge extends StatelessWidget {
  const Smudge({super.key, this.strokes = .level, this.seed = 0, this.phase});

  final SmudgeStrokes strokes;

  /// Another seed gives the patch another shape.
  final int seed;

  /// The place in the loop, from 0 to 1, where 1 looks as 0 does: a wave runs
  /// over the characters. A loop is drawn for 8 seconds and holds two waves. A
  /// smudge that shimmers is a little stronger than one that stands still, for
  /// which this is null.
  final double? phase;

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
