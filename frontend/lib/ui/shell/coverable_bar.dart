import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/state_after_build.dart';

/// The part of the frame's bar that stands above its tabs. While
/// [PanelArea.isPlayerCovered] a screen reader does not find [child] and the
/// keyboard focus does not go into it. It looks the same and keeps its state.
class CoverableBar extends StatefulWidget {
  const CoverableBar({super.key, required this.area, required this.child});

  final PanelArea area;
  final Widget child;

  @override
  State<CoverableBar> createState() => _CoverableBarState();
}

class _CoverableBarState extends State<CoverableBar> with StateAfterBuild {
  late bool _isCovered = widget.area.isPlayerCovered.value;

  /// Around the parts of [CoverableBar.child] that take the focus.
  final _focus = FocusNode(debugLabel: 'CoverableBar');

  @override
  void initState() {
    super.initState();
    widget.area.isPlayerCovered.addListener(_followArea);
  }

  @override
  void didUpdateWidget(CoverableBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.area == oldWidget.area) return;
    oldWidget.area.isPlayerCovered.removeListener(_followArea);
    widget.area.isPlayerCovered.addListener(_followArea);
    _takeCover();
  }

  @override
  void dispose() {
    widget.area.isPlayerCovered.removeListener(_followArea);
    _focus.dispose();
    super.dispose();
  }

  /// A route that closes gives the focus back at once, before this is built
  /// again, so the parts can take it from now on. A route that opens has the
  /// focus by the next build; were they closed to it earlier, the one that had
  /// it would be forgotten.
  void _followArea() {
    if (!widget.area.isPlayerCovered.value) {
      _focus.descendantsAreFocusable = true;
    }
    setStateAfterBuild(_takeCover);
  }

  void _takeCover() => _isCovered = widget.area.isPlayerCovered.value;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    excluding: _isCovered,
    child: Focus(
      focusNode: _focus,
      canRequestFocus: false,
      skipTraversal: true,
      includeSemantics: false,
      descendantsAreFocusable: !_isCovered,
      child: widget.child,
    ),
  );
}
