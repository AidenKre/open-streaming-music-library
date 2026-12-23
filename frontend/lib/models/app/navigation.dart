import 'package:flutter/foundation.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:riverpod/riverpod.dart';

/// The shell's tabs, in the order the bottom navigation lists them.
enum ShellTab {
  home,
  library,
  search,
  queue;

  /// The tab's name as the user reads it.
  String get label => switch (this) {
    home => 'Home',
    library => 'Library',
    search => 'Search',
    queue => 'Queue',
  };
}

/// Where the user is, as plain data: the shown tab, the pages of every tab
/// and how far each page is scrolled.
///
/// A tab's root is no destination: an empty stack means the tab shows its
/// root. Offsets are in logical pixels, and a page never scrolled is at 0.
@immutable
final class NavigationState {
  const NavigationState({
    this.tab = ShellTab.home,
    this.stacks = const {},
    this.offsets = const {},
    this.rootOffsets = const {},
  });

  final ShellTab tab;

  /// The pages above each tab's root, bottom first.
  final Map<ShellTab, List<Destination>> stacks;

  final Map<Destination, double> offsets;

  final Map<ShellTab, double> rootOffsets;

  /// The pages above [tab]'s root, bottom first. The list cannot be changed,
  /// and is the same instance until that stack changes.
  List<Destination> stackOf(ShellTab tab) =>
      stacks[tab] ?? const <Destination>[];

  /// The pages to build above the shown tab's root. Other tabs' pages are
  /// not built.
  List<Destination> get pages => stackOf(tab);

  /// Whether [destination] is a page of some tab, shown or not.
  bool isOpen(Destination destination) =>
      stacks.values.any((stack) => stack.contains(destination));

  double offsetOf(Destination destination) => offsets[destination] ?? 0;

  double rootOffsetOf(ShellTab tab) => rootOffsets[tab] ?? 0;
}

abstract interface class NavigationCommands {
  /// Shows [tab] as it was left.
  void selectTab(ShellTab tab);

  /// Puts [destination] on top of the shown tab, or of [tab] when one is
  /// named, which is then shown.
  void open(Destination destination, {ShellTab? tab});

  /// Removes the shown tab's top page. False at its root.
  ///
  /// The page's scroll offset goes with it, unless an equal destination is
  /// still open on some tab.
  bool pop();

  /// Ignored unless [destination] is open on some tab, so a page that reports
  /// while it closes leaves nothing behind.
  void setScrollOffset(Destination destination, double offset);

  void setRootScrollOffset(ShellTab tab, double offset);
}

class Navigation extends Notifier<NavigationState>
    implements NavigationCommands {
  @override
  NavigationState build() => const NavigationState();

  @override
  void selectTab(ShellTab tab) {
    if (tab == state.tab) return;
    _replace(tab: tab);
  }

  @override
  void open(Destination destination, {ShellTab? tab}) {
    final target = tab ?? state.tab;
    final stacks = _withStack(target, [...state.stackOf(target), destination]);
    _replace(tab: target, stacks: stacks);
  }

  @override
  bool pop() {
    final stack = state.pages;
    if (stack.isEmpty) return false;
    final stacks = _withStack(state.tab, stack.sublist(0, stack.length - 1));
    final offsets = Map.of(state.offsets);
    if (!NavigationState(stacks: stacks).isOpen(stack.last)) {
      offsets.remove(stack.last);
    }
    _replace(
      stacks: stacks,
      offsets: Map<Destination, double>.unmodifiable(offsets),
    );
    return true;
  }

  @override
  void setScrollOffset(Destination destination, double offset) {
    if (!state.isOpen(destination)) return;
    _replace(
      offsets: Map<Destination, double>.unmodifiable({
        ...state.offsets,
        destination: offset,
      }),
    );
  }

  @override
  void setRootScrollOffset(ShellTab tab, double offset) {
    _replace(
      rootOffsets: Map<ShellTab, double>.unmodifiable({
        ...state.rootOffsets,
        tab: offset,
      }),
    );
  }

  Map<ShellTab, List<Destination>> _withStack(
    ShellTab tab,
    List<Destination> stack,
  ) => Map<ShellTab, List<Destination>>.unmodifiable({
    ...state.stacks,
    tab: List<Destination>.unmodifiable(stack),
  });

  void _replace({
    ShellTab? tab,
    Map<ShellTab, List<Destination>>? stacks,
    Map<Destination, double>? offsets,
    Map<ShellTab, double>? rootOffsets,
  }) {
    state = NavigationState(
      tab: tab ?? state.tab,
      stacks: stacks ?? state.stacks,
      offsets: offsets ?? state.offsets,
      rootOffsets: rootOffsets ?? state.rootOffsets,
    );
  }
}

final navigationProvider = NotifierProvider<Navigation, NavigationState>(
  Navigation.new,
);

final navigationCommandsProvider = Provider<NavigationCommands>(
  (ref) => ref.watch(navigationProvider.notifier),
);
