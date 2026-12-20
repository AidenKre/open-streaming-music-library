import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';

import 'navigation_harness.dart';

OpenAlbum _album(int id) => OpenAlbum(AlbumScope(artistId: 1, albumId: id));

void _expectAtTopOfScreen(WidgetTester tester, int row) {
  expect(tester.getTopLeft(find.text('row $row')).dy, 0);
}

void _tabSwitchTests() {
  testWidgets('a tab switch keeps the other tab\'s pages and rows', (
    tester,
  ) async {
    final harness = NavigationHarness(tester);
    harness.commands.selectTab(ShellTab.library);
    await harness.show();
    await harness.scrollToRow(12);
    harness.commands.open(_album(1));
    await harness.show();
    await harness.scrollToRow(30);

    harness.commands.selectTab(ShellTab.search);
    await harness.show();

    expect(harness.firstRow, 0);
    expect(harness.isBuilt(ShellTab.search), isTrue);
    expect(harness.isBuilt(ShellTab.library), isFalse);
    expect(harness.isBuilt(ShellTab.library, _album(1)), isFalse);

    harness.commands.selectTab(ShellTab.library);
    await harness.show();

    expect(harness.firstRow, 30);
    _expectAtTopOfScreen(tester, 30);
    expect(harness.isBuilt(ShellTab.search), isFalse);
  });
}

void _restoreTests() {
  testWidgets('each tab root comes back to its own row', (tester) async {
    final harness = NavigationHarness(tester);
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
    final harness = NavigationHarness(tester);
    harness.commands.open(_album(1));
    await harness.show();
    await harness.scrollToRow(9);
    harness.commands.open(_album(2));
    await harness.show();
    expect(harness.firstRow, 0);
    await harness.scrollToRow(40);
    // Away and back, so the page below is built again from the state.
    harness.commands.selectTab(ShellTab.search);
    await harness.show();
    harness.commands.selectTab(ShellTab.home);
    await harness.show();

    harness.commands.pop();
    await harness.show();

    _expectAtTopOfScreen(tester, 9);
  });
}

void main() {
  group('state survives a tab switch', _tabSwitchTests);
  group('scroll restore with fixed row heights', _restoreTests);
}
