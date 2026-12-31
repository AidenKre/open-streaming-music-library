import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';

import '../../helpers/album_destination.dart';
import '../../helpers/close_top_page.dart';
import '../../helpers/ticking.dart';
import 'tab_navigators_harness.dart';

void main() {
  group('state survives a tab switch', _tabSwitchTests);
  group('scroll restore with fixed row heights', _restoreTests);
  group('a tab that stays mounted', _mountedTabTests);
  group('a press on a tab', _pressTests);
  group('pages from the state', _pageTests);
}

void _expectAtTopOfScreen(WidgetTester tester, int row) {
  expect(tester.getTopLeft(find.text('row $row')).dy, 0);
}

void _tabSwitchTests() {
  testWidgets('a tab switch keeps the other tab\'s pages and rows', (
    tester,
  ) async {
    final harness = TabsHarness(tester);
    harness.commands.selectTab(ShellTab.library);
    await harness.show();
    await harness.scrollToRow(12);
    harness.commands.open(albumDestination(1));
    await harness.show();
    await harness.scrollToRow(30);

    harness.commands.selectTab(ShellTab.search);
    await harness.show();

    expect(harness.firstRow, 0);
    expect(harness.isBuilt(ShellTab.search), isTrue);
    expect(harness.isBuilt(ShellTab.library), isFalse);
    expect(harness.isBuilt(albumDestination(1)), isFalse);
    expect(harness.state.stackOf(ShellTab.library), [albumDestination(1)]);

    harness.commands.selectTab(ShellTab.library);
    await harness.show();

    expect(harness.isShown(albumDestination(1)), isTrue);
    expect(harness.firstRow, 30);
    _expectAtTopOfScreen(tester, 30);
    expect(harness.isBuilt(ShellTab.search), isFalse);
  });
}

void _restoreTests() {
  testWidgets('each tab root comes back to its own row', (tester) async {
    final harness = TabsHarness(tester);
    await harness.show();
    await harness.scrollToRow(7);
    harness.commands.selectTab(ShellTab.queue);
    await harness.show();
    await harness.scrollToRow(19);

    harness.commands.selectTab(ShellTab.home);
    await harness.show();
    _expectAtTopOfScreen(tester, 7);

    harness.commands.selectTab(ShellTab.queue);
    await harness.show();
    _expectAtTopOfScreen(tester, 19);
  });

  testWidgets('going back shows the page below at its row', (tester) async {
    final harness = TabsHarness(tester);
    harness.commands.open(albumDestination(1));
    await harness.show();
    await harness.scrollToRow(9);
    harness.commands.open(albumDestination(2));
    await harness.show();
    expect(harness.firstRow, 0);
    await harness.scrollToRow(40);
    // Away and back, so the page below is built again from the state.
    harness.commands.selectTab(ShellTab.search);
    await harness.show();
    harness.commands.selectTab(ShellTab.home);
    await harness.show();

    closeTopPage(harness.container);
    await harness.show();

    _expectAtTopOfScreen(tester, 9);
  });

  testWidgets('the same album twice in a tab is two pages, each at its own '
      'row', (tester) async {
    final harness = TabsHarness(tester);
    harness.commands.open(albumDestination(1));
    await harness.show();
    await harness.scrollToRow(9);
    harness.commands.open(albumDestination(1));
    await harness.show();
    expect(harness.firstRow, 0);
    await harness.scrollToRow(40);

    // Away and back, so both pages are built again from the state.
    harness.commands.selectTab(ShellTab.search);
    await harness.show();
    harness.commands.selectTab(ShellTab.home);
    await harness.show();
    expect(harness.firstRow, 40);

    await tester.binding.handlePopRoute();
    await harness.show();
    expect(harness.state.pages, [albumDestination(1)]);
    expect(harness.isShown(albumDestination(1)), isTrue);
    expect(harness.firstRow, 9);
  });

  testWidgets('a page is not built again while it scrolls', (tester) async {
    final harness = TabsHarness(tester);
    harness.commands.open(albumDestination(1));
    await harness.show();
    final builds = harness.builds[albumDestination(1)];

    await harness.scrollToRow(3);
    await harness.scrollToRow(8);

    final page = OpenPage(ShellTab.home, 0, albumDestination(1));
    expect(harness.state.offsetOf(page), 8 * RowsPage.rowHeight);
    expect(harness.builds[albumDestination(1)], builds);
  });
}

void _mountedTabTests() {
  testWidgets('is built from the start, and moves only while it is shown', (
    tester,
  ) async {
    var ticks = 0;
    final harness = TabsHarness(
      tester,
      mountedTabs: {ShellTab.search},
      roots: {
        ShellTab.search: Ticking(
          onTick: () => ticks++,
          child: const Text('search'),
        ),
      },
    );
    Future<int> ticksInTenFrames() async {
      await tester.pump();
      final before = ticks;
      for (var frame = 0; frame < 10; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      return ticks - before;
    }

    await harness.mount();
    expect(find.text('search', skipOffstage: false), findsOneWidget);
    expect(find.text('search'), findsNothing);
    expect(await ticksInTenFrames(), 0);

    harness.commands.selectTab(ShellTab.search);
    expect(await ticksInTenFrames(), isPositive);
    expect(find.text('search'), findsOneWidget);

    harness.commands.selectTab(ShellTab.home);
    expect(await ticksInTenFrames(), 0);
    expect(find.text('search'), findsNothing);
  });

  testWidgets('keeps its pages built while it is hidden, and the others do '
      'not', (tester) async {
    final harness = TabsHarness(tester, mountedTabs: {ShellTab.library});
    harness.commands.open(albumDestination(1));
    harness.commands.open(albumDestination(2), tab: ShellTab.library);
    await harness.show();
    await harness.scrollToRow(5);
    final state = tester.state(find.byType(RowsPage));

    harness.commands.selectTab(ShellTab.search);
    await harness.show();
    expect(harness.isBuilt(albumDestination(2)), isTrue);
    expect(harness.isShown(albumDestination(2)), isFalse);
    expect(harness.isBuilt(albumDestination(1)), isFalse);
    expect(harness.firstRow, 0, reason: 'the root of Search');

    harness.commands.selectTab(ShellTab.library);
    await harness.show();
    expect(tester.state(find.byType(RowsPage)), same(state));
    expect(harness.firstRow, 5);
  });

  testWidgets('has the keyboard focus only while it is shown', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final harness = TabsHarness(
      tester,
      mountedTabs: {ShellTab.search},
      roots: {ShellTab.search: TextField(focusNode: focus, autofocus: true)},
    );
    await harness.show();
    expect(focus.hasFocus, isFalse, reason: 'hidden from the start');

    harness.commands.selectTab(ShellTab.search);
    await harness.show();
    focus.requestFocus();
    await harness.show();
    expect(focus.hasFocus, isTrue);

    harness.commands.selectTab(ShellTab.home);
    await harness.show();
    expect(focus.hasFocus, isFalse);
  });
}

void _pressTests() {
  testWidgets('shows another tab as it was left, and sends the shown one to '
      'its root', (tester) async {
    final harness = TabsHarness(tester);
    harness.commands
      ..open(albumDestination(1), tab: ShellTab.library)
      ..open(albumDestination(2))
      ..selectTab(ShellTab.home);
    await harness.show();

    await harness.pressTab(ShellTab.library);
    expect(harness.state.tab, ShellTab.library);
    expect(harness.isShown(albumDestination(2)), isTrue);

    await harness.pressTab(ShellTab.library);
    expect(harness.state.pages, isEmpty);
    expect(harness.isShown(ShellTab.library), isTrue);
    expect(harness.isBuilt(albumDestination(1)), isFalse);
  });

  testWidgets('does not ask the pages that it closes', (tester) async {
    final harness = TabsHarness(
      tester,
      pages: {
        albumDestination(1): const PopScope(
          canPop: false,
          child: Text('refuses'),
        ),
      },
    );
    harness.commands.open(albumDestination(1));
    await harness.show();
    expect(find.text('refuses'), findsOneWidget);

    await harness.pressTab(ShellTab.home);
    expect(harness.state.pages, isEmpty);
    expect(harness.isShown(ShellTab.home), isTrue);
    expect(find.text('refuses', skipOffstage: false), findsNothing);
  });

  testWidgets('tells only the root of the shown tab, when it is there '
      'already, to go to its top', (tester) async {
    final harness = TabsHarness(tester);
    harness.commands.open(albumDestination(1), tab: ShellTab.library);
    await harness.show();
    await harness.pressTab(ShellTab.library);
    final first = harness.toTopCount;

    await harness.pressTab(ShellTab.library);
    expect(harness.toTopCount, first + 1);
    await harness.pressTab(ShellTab.library);
    expect(harness.toTopCount, first + 2);

    harness.commands.open(albumDestination(1));
    await harness.show();
    await harness.pressTab(ShellTab.library);
    expect(harness.isShown(ShellTab.library), isTrue);
    expect(harness.toTopCount, first + 2, reason: 'it had a page above it');

    await harness.pressTab(ShellTab.home);
    await harness.pressTab(ShellTab.home);
    await harness.pressTab(ShellTab.library);
    expect(harness.toTopCount, first + 2, reason: 'another tab was pressed');
  });

  testWidgets('on Queue shows its tab, and goes to the root and to the top of '
      'it as on any other', (tester) async {
    final harness = TabsHarness(tester);
    harness.commands.open(albumDestination(1));
    await harness.show();

    await harness.pressTab(ShellTab.queue);
    expect(harness.state.tab, ShellTab.queue);
    expect(harness.isShown(ShellTab.queue), isTrue);
    expect(harness.state.stackOf(.home), [albumDestination(1)]);

    harness.commands.open(albumDestination(2), tab: ShellTab.queue);
    await harness.show();
    await harness.pressTab(ShellTab.queue);
    expect(harness.isShown(ShellTab.queue), isTrue);
    expect(harness.state.pages, isEmpty);
    final first = harness.toTopCount;
    await harness.pressTab(ShellTab.queue);
    expect(harness.toTopCount, first + 1);
  });
}

void _pageTests() {
  for (final (platform, isShown) in [
    (TargetPlatform.macOS, true),
    (TargetPlatform.iOS, false),
  ]) {
    testWidgets('the scrollbar of a root and of a page '
        '${isShown ? 'shows' : 'does not show'} from the start on '
        '${platform.name}', (tester) async {
      final harness = TabsHarness(tester, platform: platform);
      await harness.show();
      expect(harness.showsScrollbar, isShown);

      harness.commands.open(albumDestination(1));
      await harness.show();
      expect(harness.showsScrollbar, isShown);
    });
  }

  testWidgets('a destination that is an action cannot be a page', (
    tester,
  ) async {
    final harness = TabsHarness(tester);
    harness.commands.open(const OpenEditConflict());
    await harness.mount();
    expect(tester.takeException(), isStateError);
  });
}
