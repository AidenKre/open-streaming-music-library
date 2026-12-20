import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/shell_tab.dart';
import 'package:riverpod/riverpod.dart';

/// A stand-in for the shell: it builds the current tab's root and pages from
/// the navigation state, each a list of rows of one fixed height.
class NavigationHarness {
  NavigationHarness(this.tester) : container = ProviderContainer.test();

  static const rowHeight = 50.0;

  final WidgetTester tester;
  final ProviderContainer container;

  NavigationCommands get commands => container.read(navigationCommandsProvider);

  /// Builds the screen for the state as it is now.
  Future<void> show() async {
    final state = container.read(navigationProvider);
    final pages = <Destination?>[null, ...state.pages];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 300,
            height: 400,
            child: Stack(
              children: [
                for (final (index, page) in pages.indexed)
                  Offstage(
                    key: ValueKey((state.tab, page)),
                    offstage: index != pages.length - 1,
                    child: _page(state, page),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Scrolls the visible page so that [row] is its first one.
  Future<void> scrollToRow(int row) async {
    tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position
        .jumpTo(row * rowHeight);
    await tester.pump();
  }

  /// The first row of the visible page.
  int get firstRow =>
      (tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels /
              rowHeight)
          .round();

  /// Whether the page is built at all, visible or not.
  bool isBuilt(ShellTab tab, [Destination? page]) => find
      .byKey(ValueKey((tab, page)), skipOffstage: false)
      .evaluate()
      .isNotEmpty;

  Widget _page(NavigationState state, Destination? page) => _Rows(
    offset: page == null ? state.rootOffsetOf(state.tab) : state.offsetOf(page),
    onScroll: (offset) => page == null
        ? commands.setRootScrollOffset(state.tab, offset)
        : commands.setScrollOffset(page, offset),
  );
}

class _Rows extends StatefulWidget {
  const _Rows({required this.offset, required this.onScroll});

  final double offset;
  final void Function(double offset) onScroll;

  @override
  State<_Rows> createState() => _RowsState();
}

class _RowsState extends State<_Rows> {
  late final _controller = ScrollController(initialScrollOffset: widget.offset);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollUpdateNotification>(
        onNotification: (notification) {
          widget.onScroll(notification.metrics.pixels);
          return false;
        },
        child: ListView.builder(
          controller: _controller,
          itemExtent: NavigationHarness.rowHeight,
          itemCount: 200,
          itemBuilder: (_, index) => Text('row $index'),
        ),
      );
}
