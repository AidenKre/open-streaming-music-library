import 'package:flutter/widgets.dart';

/// A question on a torn sheet of paper with tape at its upper corners, for a
/// centred `PanelRoute`. On a phone it has 16 pixels of page at each side,
/// otherwise it is 440 pixels wide.
///
/// It is as high as its content, and leaves at least 24 pixels free at the top
/// and at the bottom of the room it is given. Where that is not enough, what is
/// above [buttons] scrolls.
class Dialog extends StatelessWidget {
  const Dialog({
    super.key,
    required this.name,
    this.isDestructive = false,
    required this.child,
    required this.buttons,
  });

  /// Printed in the middle of the head, where it scrolls with [child], and
  /// what a screen reader says when the dialog opens.
  final String name;

  /// Whether it asks before something is deleted for good. A dotted line then
  /// stands 14 pixels above the [buttons], and stays there while the content
  /// scrolls.
  final bool isDestructive;

  /// The content, as high as it likes, inside the margins of the paper. The
  /// [buttons], or the 14 pixels with the dotted line, follow without a gap.
  final Widget child;

  /// They stay in view at the foot of the dialog, side by side, equally wide
  /// and at least 48 pixels high. If one needs more than its share of the
  /// width, each has a line of its own, the last one on top.
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) =>
      throw UnimplementedError('The dialog is not drawn yet.');
}
