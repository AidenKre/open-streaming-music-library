import 'package:flutter/widgets.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_area.dart';

/// Builds the mini player. It calls [openPlayer] for a tap that opens the
/// player; its buttons do their work without it.
typedef MiniPlayerBuilder =
    Widget Function(BuildContext context, VoidCallback openPlayer);

/// What stands around the pages of someone who is signed in. From the top: a
/// top bar if [showsTopBar], the page area with [child], the [banners], the
/// mini player and the tabs.
///
/// [child] finds in its [PageFrameScope] a place for a page bar, the
/// [PanelArea] of this frame and, without a top bar, the [bell]. A page bar
/// stands in the place of the mini player for as long as its page gives it.
/// An [OsmlLayoutBuilder] in [child] has the layout of the frame's width.
///
/// The page area ends where the banners begin. [child] finds in its
/// [MediaQuery] only the insets that no bar of the frame has taken: that at
/// the top is left to it when there is no top bar.
///
/// While the on-screen keyboard is up, the banners, the mini player and the
/// tabs are hidden and the page area ends at the keyboard. The top bar goes too
/// where it would leave no room for a line of input below it. The banners take
/// at most 30% of the height of the frame; when they need more they scroll, and
/// a line above them says how many there are.
///
/// While a panel is open, all but the mini player or page bar and the tabs is
/// covered. A press on a tab and a tap that opens the player first close the
/// open panels, and do nothing more when one of them stays.
class AppFrame extends StatefulWidget {
  const AppFrame({
    super.key,
    required this.tab,
    required this.onSelectTab,
    this.queueCount,
    this.showsTopBar = false,
    this.topBarActions = const [],
    this.bell,
    this.banners = const [],
    required this.miniPlayer,
    required this.onOpenPlayer,
    required this.onBottomHeightChanged,
    required this.child,
  });

  /// The tab that is marked as the shown one.
  final ShellTab tab;

  /// Called for a press on any tab, also on the shown one.
  final ValueChanged<ShellTab> onSelectTab;

  /// The number after the name of the queue's tab, which is left out when this
  /// is 0 or, as unknown, null.
  final int? queueCount;

  /// Whether the frame has a top bar, for a page without a first line of its
  /// own. It holds the [topBarActions] and, at its right end, the [bell].
  final bool showsTopBar;

  final List<Widget> topBarActions;

  final Widget? bell;

  /// The top one first. One that has nothing to say has no height, and is not
  /// counted. Two of the same type need keys.
  final List<Widget> banners;

  /// Takes no room while what it builds has no height.
  final MiniPlayerBuilder miniPlayer;

  final VoidCallback onOpenPlayer;

  /// Is told how much of the bottom of the window the banners, the mini player
  /// or page bar and the tabs take together, with the safe area below them: at
  /// first and after each change, once the frame is drawn. It is 0 while the
  /// keyboard hides them.
  final ValueChanged<double> onBottomHeightChanged;

  final Widget child;

  @override
  State<AppFrame> createState() => _AppFrameState();
}

class _AppFrameState extends State<AppFrame> {
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
