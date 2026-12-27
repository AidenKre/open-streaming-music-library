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
  late bool _isCovered;

  /// Around the parts of [CoverableBar.child] that take the focus.
  final _focus = FocusNode(debugLabel: 'CoverableBar');

  @override
  Listenable get followed => widget.area.isPlayerCovered;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  /// A route that closes gives the focus back at once, before this is built
  /// again, so the parts can take it from now on. A route that opens has the
  /// focus by the next build; were they closed to it earlier, the one that had
  /// it would be forgotten.
  @override
  void followedChanged() {
    if (!widget.area.isPlayerCovered.value) {
      _focus.descendantsAreFocusable = true;
    }
    super.followedChanged();
  }

  @override
  void takeFollowed() => _isCovered = widget.area.isPlayerCovered.value;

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
