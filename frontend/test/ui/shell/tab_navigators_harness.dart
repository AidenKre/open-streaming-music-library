import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/shell/destination_answer.dart';
import 'package:frontend/ui/shell/destination_switch.dart';
import 'package:frontend/ui/shell/tab_navigators.dart';

import '../fake_session_controls.dart';

/// The tabs of the shell below a session host, above the place for the bar of a
/// page. The root of each tab and every page is a [RowsPage], unless [roots] or
/// [pages] has another for it.
class TabsHarness {
  TabsHarness(
    this.tester, {
    this.mountedTabs = const {},
    this.roots = const {},
    this.pages = const {},
    this.platform = TargetPlatform.iOS,
  });

  final WidgetTester tester;
  final Set<ShellTab> mountedTabs;
  final Map<ShellTab, Widget> roots;
  final Map<Destination, Widget> pages;
  final TargetPlatform platform;

  /// How often the shown tab was built for each destination or tab.
  final builds = <Object, int>{};

  /// How often the queue's action ran.
  int queueRuns = 0;

  final _tabs = GlobalKey<TabNavigatorsState>();
  final _barPlace = BottomSlotPlace();

  late final container = ProviderContainer.test(
    overrides: [
      sessionControlsProvider.overrideWithValue(FakeSessionControls()),
      destinationSwitchProvider.overrideWithValue(_answerTo),
      capabilitiesProvider.overrideWithValue(Capabilities(platform: platform)),
    ],
  );

  NavigationCommands get commands => container.read(navigationCommandsProvider);

  NavigationState get state => container.read(navigationProvider);

  DestinationAnswer _answerTo(Destination destination) =>
      destination is OpenQueue
      ? RunsAction((_, _) => queueRuns++, takesPlaceOfScreen: true)
      : OpensPage(pages[destination] ?? _rows(destination));

  Widget _rows(Object name) => RowsPage(
    name,
    onBuild: () => builds.update(name, (n) => n + 1, ifAbsent: () => 1),
  );

  /// Mounts the tabs for the state as it is now, without waiting for motion.
  Future<void> mount() => tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: SessionHost(
          pageOf: pageToPush,
          root: Scaffold(
            body: Column(
              children: [
                Expanded(
                  child: PageFrameScope(
                    place: _barPlace,
                    child: TabNavigators(
                      key: _tabs,
                      rootOf: (tab) => roots[tab] ?? _rows(tab),
                      mountedTabs: mountedTabs,
                    ),
                  ),
                ),
                BottomSlotView(place: _barPlace),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  /// Mounts the tabs, or shows what has changed, and waits until all is still.
  Future<void> show() async {
    if (_tabs.currentState == null) await mount();
    await tester.pumpAndSettle();
  }

  Future<void> pressTab(ShellTab tab) {
    _tabs.currentState!.pressTab(tab);
    return show();
  }

  Finder get _rowsInFront => find.byType(ListView);

  ScrollPosition get _position => tester
      .state<ScrollableState>(
        find.descendant(of: _rowsInFront, matching: find.byType(Scrollable)),
      )
      .position;

  /// Scrolls the visible page so that [row] is its first one.
  Future<void> scrollToRow(int row) async {
    _position.jumpTo(row * RowsPage.rowHeight);
    await tester.pump();
  }

  /// The first row of the visible page.
  int get firstRow => (_position.pixels / RowsPage.rowHeight).round();

  /// The words in the bar below the tabs, null while no page has one there.
  String? get bar => tester
      .widgetList<Text>(
        find.descendant(
          of: find.byType(BottomSlotView),
          matching: find.byType(Text),
        ),
      )
      .singleOrNull
      ?.data;

  /// How often the visible page was told to go to its top.
  int get toTopCount =>
      PageFrameScope.toTopCountOf(tester.element(_rowsInFront)) ?? 0;

  /// Whether the scrollbar of the visible page shows from the start.
  bool get showsScrollbar =>
      PageFrameScope.showsScrollbarOf(tester.element(_rowsInFront));

  /// Whether the page of [name], a destination or the tab of a root, is built
  /// at all, visible or not.
  bool isBuilt(Object name) => _find(name, skipOffstage: false);

  /// Whether the page of [name] is on the screen.
  bool isShown(Object name) => _find(name, skipOffstage: true);

  bool _find(Object name, {required bool skipOffstage}) => find
      .byWidgetPredicate(
        (widget) => widget is RowsPage && widget.name == name,
        skipOffstage: skipOffstage,
      )
      .evaluate()
      .isNotEmpty;
}

/// A page of 200 rows of one height. Like a real page it starts at the offset
/// that its scope gives and tells the scope each new one.
class RowsPage extends StatefulWidget {
  const RowsPage(this.name, {super.key, required this.onBuild});

  static const rowHeight = 50.0;

  /// A destination, or the tab of a root.
  final Object name;

  final VoidCallback onBuild;

  @override
  State<RowsPage> createState() => _RowsPageState();
}

class _RowsPageState extends State<RowsPage> {
  ScrollController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final start = PageFrameScope.startOffsetOf(context);
    _controller ??= ScrollController(initialScrollOffset: start ?? 0);
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    widget.onBuild();
    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (notification) {
        PageFrameScope.reportOffset(context, notification.metrics.pixels);
        return false;
      },
      child: ListView.builder(
        controller: _controller,
        itemExtent: RowsPage.rowHeight,
        itemCount: 200,
        itemBuilder: (_, index) => Text('row $index'),
      ),
    );
  }
}
