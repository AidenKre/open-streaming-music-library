import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// A scrollbar over the right edge of [child], a view that scrolls up and down
/// with [controller]: a thumb of [OsmlColor.firstInk], 5 pixels wide, on a
/// track of [OsmlColor.border], 3 pixels wide and as high as [child].
///
/// While a mouse is where a press would take the bar, the track is in
/// [OsmlColor.borderStrong]. While the thumb is dragged, the thumb is in
/// [OsmlColor.tap] too, also when the mouse has left the bar.
///
/// The bar takes a press in the last 13 pixels of the width of [child], and is
/// drawn in the middle of them. What is to be read or pressed in [child] ends
/// [OsmlSpace.lg] before its right edge. Dragging the thumb scrolls [child],
/// and a click on the track turns a page towards it.
///
/// A mouse and a trackpad show the bar and a finger hides it, whichever was
/// over [child] last. While it is hidden it takes no input. A finger never
/// drags the thumb: beside the bar it scrolls [child] as always.
///
/// There is no bar while all of [child] is in sight, and never a second one
/// that Flutter adds to a scroll view on a desktop.
class OsmlScrollbar extends StatefulWidget {
  const OsmlScrollbar({
    super.key,
    required this.controller,
    required this.shownAtFirst,
    required this.child,
  });

  /// The controller of the scroll view in [child], and of no other.
  final ScrollController controller;

  /// Whether the bar shows before any pointer has been over [child].
  final bool shownAtFirst;

  final Widget child;

  @override
  State<OsmlScrollbar> createState() => _OsmlScrollbarState();
}

class _OsmlScrollbarState extends State<OsmlScrollbar> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
