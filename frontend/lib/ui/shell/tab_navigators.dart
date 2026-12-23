import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

/// The shown tab: its root and the pages above it, as [navigationProvider] has
/// them. Each page is what [destinationSwitchProvider] answers to its
/// destination. An answer that is no page throws a [StateError].
///
/// The root and the pages of a hidden tab are not built, but for the tabs in
/// [mountedTabs]. Those are built from the start and keep their state; while
/// hidden they are not drawn, have no focus and their tickers are off.
///
/// The root and each page have a [PageFrameScope] of their own. It starts them
/// at the scroll offset the navigation has kept, and keeps each new one there.
///
/// The system's back asks the top route of the shown tab to pop. A page that
/// refuses stays, and one that goes leaves the navigation too. At a root
/// nothing happens. Escape does the same, by the rules of `goBackOnEscape`.
class TabNavigators extends ConsumerStatefulWidget {
  const TabNavigators({
    super.key,
    required this.rootOf,
    this.mountedTabs = const {},
  });

  /// Builds the root of a tab.
  final Widget Function(ShellTab tab) rootOf;

  final Set<ShellTab> mountedTabs;

  @override
  ConsumerState<TabNavigators> createState() => TabNavigatorsState();
}

class TabNavigatorsState extends ConsumerState<TabNavigators> {
  /// Does what a press on [tab] in the bar does. Another tab than the shown
  /// one is shown as it was left. The shown one goes to its root, without
  /// asking its pages; at its root already, the [PageFrameScope.toTopCount] of
  /// the root rises. The queue's tab does what [openDestination] does for the
  /// queue, whichever tab is shown.
  void pressTab(ShellTab tab) => throw UnimplementedError();

  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
