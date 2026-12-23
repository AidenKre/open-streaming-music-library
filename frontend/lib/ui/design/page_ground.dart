import 'package:flutter/widgets.dart';

/// The paper every page stands on: the background colour with fine grain, a few
/// faint streaks and a print in both plate inks along the right edge. On a wide
/// layout there is a grey edge beside that print and a wedge at the left.
///
/// It is opaque, fills the box it is given and takes no press. What scrolls or
/// changes over it does not paint it again.
///
/// It is printed into one image, which is there in the first frame. Grounds of
/// one theme, size and pixel ratio share it, and only the image in use is kept.
/// Another theme prints a new one at once. While the size changes, the old
/// image is stretched over the box; the new one is printed when the size has
/// been the same for 200 milliseconds.
class PageGround extends StatelessWidget {
  const PageGround({super.key});

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
