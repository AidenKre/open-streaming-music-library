import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Lets the two arrow keys of [axis] move the focus between the parts of
/// [child] that take it, which stand in one line. At both ends it stays.
class ArrowKeys extends StatelessWidget {
  const ArrowKeys({super.key, required this.axis, required this.child});

  final Axis axis;
  final Widget child;

  KeyEventResult _keyPressed(FocusNode group, KeyEvent event) {
    final (back, forward) = switch (axis) {
      .horizontal => (
        LogicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.arrowRight,
      ),
      .vertical => (LogicalKeyboardKey.arrowUp, LogicalKeyboardKey.arrowDown),
    };
    bool isPress(LogicalKeyboardKey key) =>
        SingleActivator(key).accepts(event, HardwareKeyboard.instance);

    if (isPress(back)) {
      _move(group, isForward: false);
    } else if (isPress(forward)) {
      _move(group, isForward: true);
    } else {
      return .ignored;
    }
    return .handled;
  }

  void _move(FocusNode group, {required bool isForward}) {
    final parts = group.traversalDescendants.toList()
      ..sort((a, b) => _startOf(a).compareTo(_startOf(b)));
    final next =
        parts.indexWhere((part) => part.hasFocus) + (isForward ? 1 : -1);
    if (next < 0 || next >= parts.length) return;
    FocusTraversalPolicy.defaultTraversalRequestFocusCallback(
      parts[next],
      alignment: isForward ? 1 : 0,
      alignmentPolicy: isForward ? .keepVisibleAtEnd : .keepVisibleAtStart,
    );
  }

  double _startOf(FocusNode part) => switch (axis) {
    .horizontal => part.rect.left,
    .vertical => part.rect.top,
  };

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    includeSemantics: false,
    onKeyEvent: _keyPressed,
    child: child,
  );
}
