import 'package:flutter/foundation.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/shell_tab.dart';
import 'package:riverpod/riverpod.dart';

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

  /// The shown tab.
  final ShellTab tab;

  /// The pages above each tab's root, bottom first.
  final Map<ShellTab, List<Destination>> stacks;

  /// The scroll offset of each scrolled destination.
  final Map<Destination, double> offsets;

  /// The scroll offset of each scrolled tab root.
  final Map<ShellTab, double> rootOffsets;

  /// The pages above [tab]'s root, bottom first. The list cannot be changed,
  /// and is the same instance until that stack changes.
  List<Destination> stackOf(ShellTab tab) => throw UnimplementedError();

  /// The pages to build above the shown tab's root. Other tabs' pages are
  /// not built.
  List<Destination> get pages => throw UnimplementedError();

  /// Where [destination]'s page was left.
  double offsetOf(Destination destination) => throw UnimplementedError();

  /// Where [tab]'s root was left.
  double rootOffsetOf(ShellTab tab) => throw UnimplementedError();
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
  NavigationState build() => throw UnimplementedError();

  @override
  void selectTab(ShellTab tab) => throw UnimplementedError();

  @override
  void open(Destination destination, {ShellTab? tab}) =>
      throw UnimplementedError();

  @override
  bool pop() => throw UnimplementedError();

  @override
  void setScrollOffset(Destination destination, double offset) =>
      throw UnimplementedError();

  @override
  void setRootScrollOffset(ShellTab tab, double offset) =>
      throw UnimplementedError();
}

final navigationProvider = NotifierProvider<Navigation, NavigationState>(
  Navigation.new,
);

final navigationCommandsProvider = Provider<NavigationCommands>(
  (ref) => ref.watch(navigationProvider.notifier),
);
