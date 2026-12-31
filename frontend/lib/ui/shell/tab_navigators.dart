import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/session/go_back_on_escape.dart';
import 'package:frontend/ui/shell/destination_answer.dart';
import 'package:frontend/ui/shell/destination_switch.dart';
import 'package:frontend/ui/shell/page_slide.dart';

/// The shown tab: its root and the pages above it, as [navigationProvider] has
/// them. Each page is what [destinationSwitchProvider] answers to its
/// destination. An answer that is no page of a tab throws a [StateError].
///
/// The root and the pages of a hidden tab are not built, but for the tabs in
/// [mountedTabs]. Those are built also before they are first shown and keep
/// their state; while hidden they are not drawn, have no focus and their
/// tickers are off.
///
/// The root and each page have a [PageFrameScope] of their own. It starts them
/// at the scroll offset the navigation has kept, and keeps each new one there,
/// with what the list shows at it. On a computer their scrollbars show from the
/// start.
/// Only the top one of the shown tab is in view, also under a menu or a sheet
/// and as soon as the page above it is closed.
///
/// Pages move as [PageSlide] has it, also those that an old page opens itself.
/// A page that closes slides out, and [onPageGone] is told when it has. In a
/// tab that was hidden until now nobody saw the page, so it goes at once. Nor
/// does a page slide in that was in front on the tab shown before as well.
///
/// The system's back asks the top route of the shown tab to pop. A page that
/// refuses stays, and one that goes leaves the navigation too. At a root
/// nothing happens. Escape does the same, by the rules of `goBackOnEscape`.
class TabNavigators extends ConsumerStatefulWidget {
  const TabNavigators({
    super.key,
    required this.rootOf,
    this.mountedTabs = const {},
    this.onPageGone,
  });

  /// Builds the root of a tab.
  final Widget Function(ShellTab tab) rootOf;

  final Set<ShellTab> mountedTabs;

  /// Is told of each closed page once nothing of it is on screen any more.
  final ValueChanged<OpenPage>? onPageGone;

  @override
  ConsumerState<TabNavigators> createState() => TabNavigatorsState();
}

class TabNavigatorsState extends ConsumerState<TabNavigators> {
  final _navigators = {
    for (final tab in ShellTab.values)
      tab: GlobalKey<NavigatorState>(debugLabel: 'tab ${tab.name}'),
  };

  /// How often the root of each tab was told to go to its top.
  final _toTopCounts = {for (final tab in ShellTab.values) tab: 0};

  /// The tab that was shown until this build.
  ShellTab? _shownBefore;

  /// The page that was in front until this build, null for a root.
  Destination? _frontBefore;

  /// Does what a press on [tab] in the bar does. Another tab than the shown
  /// one is shown as it was left. The shown one goes to its root by
  /// [showTabRoot], which only unsaved changes hold back; at its root already,
  /// the [PageFrameScope.toTopCount] of the root rises.
  void pressTab(ShellTab tab) {
    final commands = ref.read(navigationCommandsProvider);
    final state = ref.read(navigationProvider);
    if (tab != state.tab) {
      commands.selectTab(tab);
      return;
    }
    final navigator = _navigators[tab]!.currentState;
    final isAtRoot = state.pages.isEmpty && !(navigator?.canPop() ?? false);
    if (isAtRoot) {
      setState(() => _toTopCounts.update(tab, (count) => count + 1));
      return;
    }
    if (!showTabRoot(ref, tab)) return;
    // An open menu, and what an old page has pushed itself, is on no stack.
    navigator?.popUntil((route) => route.isFirst);
  }

  void _goBack() {
    final shown = ref.read(navigationProvider).tab;
    unawaited(_navigators[shown]!.currentState?.maybePop());
  }

  Widget _pageFor(Destination destination) =>
      switch (ref.watch(destinationSwitchProvider)(destination)) {
        OpensPage(:final page) => page,
        OpensAboveFrame() || ShowsTabRoot() || RunsAction() => throw StateError(
          '${destination.runtimeType} is no page of a tab.',
        ),
      };

  @override
  Widget build(BuildContext context) {
    // Not the offsets, which change while a page scrolls.
    final (shown, _) = ref.watch(
      navigationProvider.select((state) => (state.tab, state.stacks)),
    );
    final wasShown = shown == _shownBefore;
    _shownBefore = shown;
    final page = ref.read(navigationProvider).openPagesOf(shown).lastOrNull;
    final front = page?.destination;
    final keepsFront = front != null && front == _frontBefore;
    _frontBefore = front;
    return PopScope<Object?>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _goBack();
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (_, event) => goBackOnEscape(event, goBack: _goBack),
        child: PageFrameScope(
          showsScrollbar: ref.watch(
            capabilitiesProvider.select((can) => can.showsScrollbarAtFirst),
          ),
          child: _InView(
            tab: shown,
            page: page,
            child: Theme(
              data: Theme.of(
                context,
              ).copyWith(pageTransitionsTheme: const PageSlide()),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  for (final tab in ShellTab.values)
                    if (tab == shown || widget.mountedTabs.contains(tab))
                      Visibility(
                        key: ValueKey(tab),
                        visible: tab == shown,
                        maintainState: true,
                        child: _buildNavigator(
                          tab,
                          transitions: tab == shown && wasShown
                              ? const DefaultTransitionDelegate<void>()
                              : _FromHiddenTab(slidesIn: !keepsFront),
                        ),
                      ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNavigator(
    ShellTab tab, {
    required TransitionDelegate<void> transitions,
  }) {
    final state = ref.read(navigationProvider);
    final commands = ref.watch(navigationCommandsProvider);
    return Navigator(
      key: _navigators[tab],
      transitionDelegate: transitions,
      onDidRemovePage: (removed) {
        // The navigation may have closed the page first.
        if (removed.key case ValueKey<OpenPage>(value: final page)) {
          commands.close(page);
        }
      },
      pages: [
        MaterialPage<void>(
          key: ValueKey(tab),
          child: _PageScope(
            tab: tab,
            page: null,
            start: (
              offset: state.rootOffsetOf(tab),
              listValue: state.rootListValueOf(tab),
            ),
            onScrolled: (to) => commands.setRootScrollOffset(
              tab,
              to.offset,
              listValue: to.listValue,
            ),
            toTopCount: _toTopCounts[tab],
            child: widget.rootOf(tab),
          ),
        ),
        for (final page in state.openPagesOf(tab))
          _ClosablePage(
            key: ValueKey(page),
            onGone: () {
              if (mounted) widget.onPageGone?.call(page);
            },
            child: _PageScope(
              tab: tab,
              page: page,
              start: (
                offset: state.offsetOf(page),
                listValue: state.listValueOf(page),
              ),
              onScrolled: (to) => commands.setScrollOffset(
                page,
                to.offset,
                listValue: to.listValue,
              ),
              child: _pageFor(page.destination),
            ),
          ),
      ],
    );
  }
}

/// A page above a root. It calls [onGone] once it has left its navigator, with
/// its motion.
class _ClosablePage extends MaterialPage<void> {
  const _ClosablePage({
    required super.key,
    required this.onGone,
    required super.child,
  });

  final VoidCallback onGone;

  @override
  Route<void> createRoute(BuildContext context) {
    final route = super.createRoute(context) as ModalRoute<void>;
    unawaited(route.completed.then((_) => onGone()));
    return route;
  }
}

/// Takes closed pages away without motion, and brings new ones without it
/// unless [slidesIn].
class _FromHiddenTab extends DefaultTransitionDelegate<void> {
  const _FromHiddenTab({required this.slidesIn});

  final bool slidesIn;

  @override
  Iterable<RouteTransitionRecord> resolve({
    required List<RouteTransitionRecord> newPageRouteHistory,
    required Map<RouteTransitionRecord?, RouteTransitionRecord>
    locationToExitingPageRoute,
    required Map<RouteTransitionRecord?, List<RouteTransitionRecord>>
    pageRouteToPagelessRoutes,
  }) {
    for (final page in locationToExitingPageRoute.values) {
      for (final leaving in [page, ...?pageRouteToPagelessRoutes[page]]) {
        if (leaving.isWaitingForExitingDecision) {
          leaving.markForComplete(leaving.route.currentResult);
        }
      }
    }
    for (final page in newPageRouteHistory) {
      if (!slidesIn && page.isWaitingForEnteringDecision) page.markForAdd();
    }
    return super.resolve(
      newPageRouteHistory: newPageRouteHistory,
      locationToExitingPageRoute: locationToExitingPageRoute,
      pageRouteToPagelessRoutes: pageRouteToPagelessRoutes,
    );
  }
}

/// Which page is in view: [page], or the root of [tab] where that is null. It
/// reaches also a page that slides out, which its navigator builds no more.
class _InView extends InheritedWidget {
  const _InView({required this.tab, required this.page, required super.child});

  final ShellTab tab;
  final OpenPage? page;

  static bool isInView(BuildContext context, ShellTab tab, OpenPage? page) {
    final shown = context.dependOnInheritedWidgetOfExactType<_InView>()!;
    return shown.tab == tab && shown.page == page;
  }

  @override
  bool updateShouldNotify(_InView old) => tab != old.tab || page != old.page;
}

/// The [PageFrameScope] of [page], or of the root of [tab] where that is null.
/// The page starts at the first [start]; a later one is where it has
/// scrolled itself.
class _PageScope extends StatefulWidget {
  const _PageScope({
    required this.tab,
    required this.page,
    required this.start,
    required this.onScrolled,
    this.toTopCount,
    required this.child,
  });

  final ShellTab tab;
  final OpenPage? page;
  final ScrollPlace start;
  final ValueChanged<ScrollPlace> onScrolled;
  final int? toTopCount;
  final Widget child;

  @override
  State<_PageScope> createState() => _PageScopeState();
}

class _PageScopeState extends State<_PageScope> {
  late final ScrollPlace _start = widget.start;
  Object? _listValue;

  @override
  Widget build(BuildContext context) => PageFrameScope(
    // A closed page that still slides out is equal to the one that is opened
    // again in its place.
    isInView:
        _InView.isInView(context, widget.tab, widget.page) &&
        ModalRoute.of(context)!.isActive,
    startOffset: _start.offset,
    startListValue: _start.listValue,
    onListValue: (value) => _listValue = value,
    onOffset: (offset) =>
        widget.onScrolled((offset: offset, listValue: _listValue)),
    toTopCount: widget.toTopCount,
    child: widget.child,
  );
}
