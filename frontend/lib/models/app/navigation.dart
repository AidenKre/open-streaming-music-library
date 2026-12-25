import 'package:flutter/foundation.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/value_equal.dart';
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

/// One page of a tab: the same destination twice in a stack is two of these.
final class OpenPage extends ValueEqual {
  const OpenPage(this.tab, this.place, this.destination);

  final ShellTab tab;

  /// The place in the tab's stack; 0 is the page right above the root.
  final int place;

  final Destination destination;

  @override
  List<Object?> get fields => [tab, place, destination];
}

/// Where the user is, as plain data: the shown tab, the pages of every tab,
/// how far each page is scrolled and how often each came to the front.
///
/// A tab's root is no destination: an empty stack means the tab shows its
/// root. Offsets are in logical pixels, and a page never scrolled is at 0.
///
/// What is in front is the top page of the shown tab, or its root. It comes to
/// the front when the page above it is closed, when all pages above a root are,
/// and when its tab is shown in place of another, also for the first time. A
/// page that is opened does not count as coming to the front, and nor does what
/// changes on a hidden tab.
@immutable
final class NavigationState {
  const NavigationState({
    this.tab = ShellTab.home,
    this.stacks = const {},
    this.offsets = const {},
    this.rootOffsets = const {},
    this.frontCounts = const {},
    this.rootFrontCounts = const {},
  });

  final ShellTab tab;

  /// The pages above each tab's root, bottom first.
  final Map<ShellTab, List<Destination>> stacks;

  final Map<OpenPage, double> offsets;

  final Map<ShellTab, double> rootOffsets;

  /// One count for each destination that is open, however often it is.
  final Map<Destination, int> frontCounts;

  final Map<ShellTab, int> rootFrontCounts;

  /// The pages above [tab]'s root, bottom first. The list cannot be changed,
  /// and is the same instance until that stack changes.
  List<Destination> stackOf(ShellTab tab) =>
      stacks[tab] ?? const <Destination>[];

  /// The same pages as [stackOf], each with its place.
  List<OpenPage> openPagesOf(ShellTab tab) => [
    for (final (place, destination) in stackOf(tab).indexed)
      OpenPage(tab, place, destination),
  ];

  /// The pages above the shown tab's root, bottom first.
  List<Destination> get pages => stackOf(tab);

  /// Whether [destination] is a page of some tab, shown or not.
  bool isOpen(Destination destination) =>
      stacks.values.any((stack) => stack.contains(destination));

  /// Whether the Settings page is open on [tab], also below another page.
  bool isInSettings(ShellTab tab) =>
      stackOf(tab).contains(const OpenSettings());

  double offsetOf(OpenPage page) => offsets[page] ?? 0;

  double rootOffsetOf(ShellTab tab) => rootOffsets[tab] ?? 0;

  /// What the list of [page] showed at its offset; null when it named nothing.
  Object? listValueOf(OpenPage page) => throw UnimplementedError();

  /// How often [destination] came to the front since it was opened, on any tab
  /// and at any place. It is 0 again once it is open on none, so a listener
  /// acts only when this rises.
  int frontCountOf(Destination destination) => frontCounts[destination] ?? 0;

  /// How often the root of [tab] came to the front.
  int rootFrontCountOf(ShellTab tab) => rootFrontCounts[tab] ?? 0;
}

abstract interface class NavigationCommands {
  /// Shows [tab] as it was left.
  void selectTab(ShellTab tab);

  /// Puts [destination] on top of the shown tab, or of [tab] when one is
  /// named, which is then shown.
  void open(Destination destination, {ShellTab? tab});

  /// Removes [page] with its scroll offset, whether its tab is shown or not.
  /// Ignored unless it is the top page of its tab.
  void close(OpenPage page);

  /// Removes every page of [tab], with their scroll offsets. That of the root
  /// stays, and so does the shown tab.
  void popToRoot(ShellTab tab);

  /// Puts the pages of [from] on top of those of [to], each where it is
  /// scrolled to, and shows [to]. None of them comes to the front by that.
  void movePages({required ShellTab from, required ShellTab to});

  /// Ignored unless [page] is open, so one that reports while it closes leaves
  /// nothing behind.
  /// [listValue] is what the page's list shows at [offset].
  void setScrollOffset(OpenPage page, double offset, {Object? listValue});

  void setRootScrollOffset(ShellTab tab, double offset);
}

class Navigation extends Notifier<NavigationState>
    implements NavigationCommands {
  @override
  NavigationState build() => const NavigationState();

  @override
  void selectTab(ShellTab tab) {
    if (tab == state.tab) return;
    _replace(tab: tab, reveals: true);
  }

  @override
  void open(Destination destination, {ShellTab? tab}) {
    final target = tab ?? state.tab;
    final stacks = _withStack(target, [...state.stackOf(target), destination]);
    _replace(tab: target, stacks: stacks);
  }

  @override
  void close(OpenPage page) {
    if (state.openPagesOf(page.tab).lastOrNull != page) return;
    _closeFrom(page.place, page.tab);
  }

  @override
  void popToRoot(ShellTab tab) {
    if (state.stackOf(tab).isNotEmpty) _closeFrom(0, tab);
  }

  @override
  void movePages({required ShellTab from, required ShellTab to}) =>
      throw UnimplementedError();

  @override
  void setScrollOffset(OpenPage page, double offset, {Object? listValue}) {
    if (!state.openPagesOf(page.tab).contains(page)) return;
    _replace(
      offsets: Map<OpenPage, double>.unmodifiable({
        ...state.offsets,
        page: offset,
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

  /// Closes the pages of [tab] from [place] up.
  void _closeFrom(int place, ShellTab tab) {
    _replace(
      stacks: _withStack(tab, state.stackOf(tab).sublist(0, place)),
      offsets: Map<OpenPage, double>.unmodifiable({
        for (final MapEntry(key: page, value: offset) in state.offsets.entries)
          if (page.tab != tab || page.place < place) page: offset,
      }),
      reveals: tab == state.tab,
    );
  }

  Map<ShellTab, List<Destination>> _withStack(
    ShellTab tab,
    List<Destination> stack,
  ) => Map<ShellTab, List<Destination>>.unmodifiable({
    ...state.stacks,
    tab: List<Destination>.unmodifiable(stack),
  });

  /// Changes what is given. With [reveals], what is then in front has come to
  /// the front.
  void _replace({
    ShellTab? tab,
    Map<ShellTab, List<Destination>>? stacks,
    Map<OpenPage, double>? offsets,
    Map<ShellTab, double>? rootOffsets,
    bool reveals = false,
  }) {
    final next = NavigationState(
      tab: tab ?? state.tab,
      stacks: stacks ?? state.stacks,
    );
    final front = next.pages.lastOrNull;
    state = NavigationState(
      tab: next.tab,
      stacks: next.stacks,
      offsets: offsets ?? state.offsets,
      rootOffsets: rootOffsets ?? state.rootOffsets,
      frontCounts: Map<Destination, int>.unmodifiable({
        for (final MapEntry(key: destination, value: count)
            in state.frontCounts.entries)
          if (next.isOpen(destination)) destination: count,
        if (reveals && front != null) front: state.frontCountOf(front) + 1,
      }),
      rootFrontCounts: reveals && front == null
          ? Map<ShellTab, int>.unmodifiable({
              ...state.rootFrontCounts,
              next.tab: state.rootFrontCountOf(next.tab) + 1,
            })
          : state.rootFrontCounts,
    );
  }
}

final navigationProvider = NotifierProvider<Navigation, NavigationState>(
  Navigation.new,
);

final navigationCommandsProvider = Provider<NavigationCommands>(
  (ref) => ref.watch(navigationProvider.notifier),
);
