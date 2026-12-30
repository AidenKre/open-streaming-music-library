import 'package:flutter/widgets.dart';

/// Whether a mouse is over a part of the screen, and whether the keyboard focus
/// is in it.
typedef HoverFocus = ({bool isHovered, bool hasFocus});

/// Reports when a mouse comes over [child] or leaves it, and when the keyboard
/// focus moves into it or out of it.
///
/// It takes no focus itself, and a screen reader hears nothing of it. The focus
/// is reported also while it is hidden since the last touch.
class HoverAndFocus extends StatefulWidget {
  const HoverAndFocus({
    super.key,
    this.hitTestBehavior = HitTestBehavior.deferToChild,
    required this.onChanged,
    required this.child,
  });

  /// Whether the empty places of [child] count for the mouse too, and whether a
  /// press on them stays away from what is behind.
  final HitTestBehavior hitTestBehavior;

  final ValueChanged<HoverFocus> onChanged;

  final Widget child;

  @override
  State<HoverAndFocus> createState() => _HoverAndFocusState();
}

class _HoverAndFocusState extends State<HoverAndFocus> {
  bool _isHovered = false;
  bool _hasFocus = false;

  void _setHovered(bool isHovered) {
    _isHovered = isHovered;
    _report();
  }

  void _setFocus(bool hasFocus) {
    _hasFocus = hasFocus;
    _report();
  }

  void _report() =>
      widget.onChanged((isHovered: _isHovered, hasFocus: _hasFocus));

  @override
  Widget build(BuildContext context) => MouseRegion(
    hitTestBehavior: widget.hitTestBehavior,
    onEnter: (_) => _setHovered(true),
    onExit: (_) => _setHovered(false),
    child: Focus(
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      onFocusChange: _setFocus,
      child: widget.child,
    ),
  );
}
