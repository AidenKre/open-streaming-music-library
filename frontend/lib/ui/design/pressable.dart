import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// Reports what a user does to one part of the screen, each kind of input on
/// its own, and gives the states it is in to [builder], which draws it.
///
/// The target is as large as the drawing, and at least 48 pixels on each side
/// where its parent leaves the room. A smaller drawing stands in its middle at
/// its own size: it gets the constraints of the parent unchanged.
///
/// The states are, of [WidgetState]:
///
/// - `hovered` while a mouse is over it, also when the last input was a touch;
/// - `focused` while the keyboard focus is on it or on a part inside it. After
///   a touch the focus is not shown until a key is used;
/// - `pressed` while a press may still become a tap;
/// - `disabled`, then the only one.
///
/// Its only look is the focus ring, a line of [OsmlColor.firstInk] along the
/// inner edge of the target, which moves nothing. It shows while the focus is
/// shown and is on this target itself.
///
/// In one that stands inside another, the inner one takes the input it has a
/// callback for, and the outer one gets the rest.
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    this.enabled = true,
    required this.onTap,
    this.onLongPress,
    this.onRightClick,
    required this.builder,
  });

  /// Whether it takes input. One that is not takes no focus and reports
  /// nothing, not even the press during which it was disabled.
  final bool enabled;

  /// Called for a tap, and for Enter and Space, once however long the key is
  /// held.
  final VoidCallback onTap;

  /// Called while the finger is still down; no tap follows. Without it a long
  /// press is a tap.
  final VoidCallback? onLongPress;

  /// Called for a right-click, and for the menu key and Shift+F10.
  final VoidCallback? onRightClick;

  final Widget Function(BuildContext context, Set<WidgetState> states) builder;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
