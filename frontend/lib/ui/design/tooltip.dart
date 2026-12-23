import 'package:flutter/widgets.dart';

import 'tokens.dart';

/// Says in a few words what [child] is, on a slip of paper beside it, while a
/// mouse is over it or the keyboard focus is shown in it.
///
/// It comes at once, and never for a touch: not for a tap, a long press, or a
/// focus that is hidden since the last touch. It stands in the nearest
/// [Overlay], below the child, or above where there is no room below, and
/// wholly on the screen. A long [message] goes on in more lines. It takes no
/// press, and [child] is laid out and pressed as without it.
///
/// The slip is in [OsmlColor.panelAlt] with a typed frame, the message in
/// [OsmlColor.text].
///
/// A screen reader hears nothing of it: the spoken label of [child] says what
/// it is.
class Tooltip extends StatefulWidget {
  const Tooltip({super.key, required this.message, required this.child})
    : assert(message != '', 'A tooltip needs a message.');

  final String message;
  final Widget child;

  @override
  State<Tooltip> createState() => _TooltipState();
}

class _TooltipState extends State<Tooltip> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
