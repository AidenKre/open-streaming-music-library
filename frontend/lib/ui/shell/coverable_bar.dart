import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/coverable.dart';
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

class _CoverableBarState extends State<CoverableBar>
    with StateAfterBuild, Coverable {
  @override
  Listenable get followed => widget.area.isPlayerCovered;

  @override
  bool get isCoveredNow => widget.area.isPlayerCovered.value;

  @override
  Widget build(BuildContext context) => buildCoverable(widget.child);
}
