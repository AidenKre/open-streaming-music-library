import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/navigation.dart';

import '../../helpers/album_destination.dart';
import 'tab_navigators_harness.dart';

void main() {
  _hiddenPageTests();
  _pressTests();
}

void _hiddenPageTests() {
  testWidgets('a page of a hidden tab that closes itself leaves the state, and '
      'the shown tab stays', (tester) async {
    final harness = TabsHarness(
      tester,
      mountedTabs: {ShellTab.library},
      pages: {albumDestination(2): const Text('saving')},
    );
    harness.commands
      ..open(albumDestination(1), tab: ShellTab.library)
      ..open(albumDestination(2))
      ..open(albumDestination(3), tab: ShellTab.home);
    await harness.show();

    List<int> counts() => [
      harness.state.frontCountOf(albumDestination(3)),
      harness.state.frontCountOf(albumDestination(1)),
    ];
    final before = counts();
    final saving = find.text('saving', skipOffstage: false);
    Navigator.of(tester.element(saving)).pop();
    await harness.show();

    expect(harness.state.tab, ShellTab.home);
    expect(harness.state.pages, [albumDestination(3)]);
    expect(harness.isShown(albumDestination(3)), isTrue);
    expect(harness.state.stackOf(ShellTab.library), [albumDestination(1)]);
    expect(counts(), before);

    harness.commands.selectTab(ShellTab.library);
    await harness.show();
    expect(harness.isShown(albumDestination(1)), isTrue);
    expect(saving, findsNothing);
  });
}

void _pressTests() {
  testWidgets('a press on the shown tab closes a menu on its root, and only '
      'the next one tells the root to go to its top', (tester) async {
    final harness = TabsHarness(
      tester,
      roots: {
        ShellTab.home: PopupMenuButton<void>(
          itemBuilder: (_) => [const PopupMenuItem(child: Text('Sort'))],
          child: ListView(children: const [Text('Menu')]),
        ),
      },
    );
    await harness.show();
    final before = harness.toTopCount;
    await tester.tap(find.text('Menu'));
    await harness.show();
    expect(find.text('Sort'), findsOneWidget);

    await harness.pressTab(ShellTab.home);
    expect(find.text('Sort'), findsNothing);
    expect(harness.toTopCount, before);

    await harness.pressTab(ShellTab.home);
    expect(harness.toTopCount, before + 1);
  });
}
