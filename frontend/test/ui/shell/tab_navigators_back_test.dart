import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';

import '../../helpers/album_destination.dart';
import '../../helpers/close_top_page.dart';
import 'tab_navigators_harness.dart';

void main() {
  _oneBackTests();
  _refusalTests();
  _aboveThePageTests();
  _fromTheStateTests();
}

/// Every way in which a user goes back.
final _waysBack = <String, Future<void> Function(WidgetTester tester)>{
  'the system': (tester) => tester.binding.handlePopRoute(),
  'Escape': (tester) => tester.sendKeyEvent(LogicalKeyboardKey.escape),
  'the button of the page': (tester) => tester.tap(find.text('Leave')),
};

/// A page with a button that goes back as the one in a page's bar does. It may
/// refuse to go, and it opens a menu on the navigator it is on.
class _Page extends StatelessWidget {
  const _Page(this.name, {this.mayLeave});

  final String name;

  /// Null: it always may.
  final ValueNotifier<bool>? mayLeave;

  @override
  Widget build(BuildContext context) {
    final page = Column(
      children: [
        Text(name),
        TextButton(
          onPressed: () => unawaited(Navigator.of(context).maybePop()),
          child: const Text('Leave'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Save and leave'),
        ),
        PopupMenuButton<void>(
          itemBuilder: (_) => [const PopupMenuItem(child: Text('Sort'))],
          child: const Text('Menu'),
        ),
      ],
    );
    final mayLeave = this.mayLeave;
    if (mayLeave == null) return page;
    return ValueListenableBuilder(
      valueListenable: mayLeave,
      builder: (_, may, page) => PopScope(canPop: may, child: page!),
      child: page,
    );
  }
}

/// The tabs with a page for each of the albums 1 to 3 open on Home, and one on
/// Library, which is not shown.
Future<TabsHarness> _threePages(WidgetTester tester) async {
  final harness = TabsHarness(
    tester,
    pages: {
      for (var id = 1; id <= 3; id++) albumDestination(id): _Page('album $id'),
    },
  );
  harness.commands
    ..open(albumDestination(1), tab: ShellTab.library)
    ..open(albumDestination(1), tab: ShellTab.home)
    ..open(albumDestination(2))
    ..open(albumDestination(3));
  await harness.show();
  expect(find.text('album 3'), findsOneWidget);
  return harness;
}

void _oneBackTests() {
  for (final MapEntry(key: way, value: goBack) in _waysBack.entries) {
    testWidgets('back by $way takes the top page alone from the screen and the '
        'state', (tester) async {
      final harness = await _threePages(tester);

      await goBack(tester);
      await harness.show();
      expect(harness.state.pages, [albumDestination(1), albumDestination(2)]);
      expect(find.text('album 2'), findsOneWidget);
      expect(find.text('album 3', skipOffstage: false), findsNothing);

      await goBack(tester);
      await harness.show();
      await goBack(tester);
      await harness.show();
      expect(harness.state.pages, isEmpty);
      expect(harness.isShown(ShellTab.home), isTrue);
      expect(harness.state.stackOf(ShellTab.library), [albumDestination(1)]);
    });
  }

  testWidgets('back at a root leaves the tab and its root', (tester) async {
    final harness = TabsHarness(tester);
    harness.commands
      ..open(albumDestination(1))
      ..selectTab(ShellTab.search);
    await harness.show();

    for (final way in ['the system', 'Escape']) {
      await _waysBack[way]!(tester);
      await harness.show();
      expect(harness.state.tab, ShellTab.search, reason: way);
      expect(harness.isShown(ShellTab.search), isTrue, reason: way);
      expect(harness.state.stackOf(ShellTab.home), [
        albumDestination(1),
      ], reason: way);
    }
  });

  testWidgets('back again while a page still slides out takes the next one', (
    tester,
  ) async {
    final harness = await _threePages(tester);
    for (var press = 0; press < 2; press++) {
      await tester.binding.handlePopRoute();
      await tester.pump();
    }
    await harness.show();
    expect(harness.state.pages, [albumDestination(1)]);
    expect(find.text('album 1'), findsOneWidget);
  });
}

void _refusalTests() {
  for (final MapEntry(key: way, value: goBack) in _waysBack.entries) {
    testWidgets('a page that refuses back by $way stays, and so does the '
        'state; when it agrees both go', (tester) async {
      final mayLeave = ValueNotifier(false);
      addTearDown(mayLeave.dispose);
      final harness = TabsHarness(
        tester,
        pages: {albumDestination(2): _Page('album 2', mayLeave: mayLeave)},
      );
      harness.commands
        ..open(albumDestination(1))
        ..open(albumDestination(2));
      await harness.show();

      await goBack(tester);
      await harness.show();
      expect(find.text('album 2'), findsOneWidget);
      expect(harness.state.pages, [albumDestination(1), albumDestination(2)]);

      mayLeave.value = true;
      await harness.show();
      await goBack(tester);
      await harness.show();
      expect(find.text('album 2', skipOffstage: false), findsNothing);
      expect(harness.state.pages, [albumDestination(1)]);
    });
  }

  testWidgets('a page that refuses back and then closes itself leaves the '
      'state too', (tester) async {
    final mayLeave = ValueNotifier(false);
    addTearDown(mayLeave.dispose);
    final harness = TabsHarness(
      tester,
      pages: {albumDestination(2): _Page('album 2', mayLeave: mayLeave)},
    );
    harness.commands
      ..open(albumDestination(1))
      ..open(albumDestination(2));
    await harness.show();

    await tester.tap(find.text('Save and leave'));
    await harness.show();
    expect(harness.isShown(albumDestination(1)), isTrue);
    expect(harness.state.pages, [albumDestination(1)]);
  });
}

void _aboveThePageTests() {
  for (final way in ['the system', 'Escape']) {
    testWidgets('back by $way closes a menu on a page, and the page only the '
        'next time', (tester) async {
      final harness = await _threePages(tester);
      await tester.tap(find.text('Menu'));
      await harness.show();
      expect(find.text('Sort'), findsOneWidget);

      await _waysBack[way]!(tester);
      await harness.show();
      expect(find.text('Sort'), findsNothing);
      expect(find.text('album 3'), findsOneWidget);
      expect(harness.state.pages, [
        albumDestination(1),
        albumDestination(2),
        albumDestination(3),
      ]);

      await _waysBack[way]!(tester);
      await harness.show();
      expect(harness.state.pages, [albumDestination(1), albumDestination(2)]);
    });
  }
}

void _fromTheStateTests() {
  testWidgets('a page that is closed in the state goes from the screen, and '
      'takes no other with it', (tester) async {
    final harness = await _threePages(tester);

    closeTopPage(harness.container);
    await harness.show();

    expect(harness.state.pages, [albumDestination(1), albumDestination(2)]);
    expect(find.text('album 2'), findsOneWidget);
    expect(find.text('album 3', skipOffstage: false), findsNothing);
  });

  testWidgets('a page that closes itself after the state has closed it takes '
      'no other with it', (tester) async {
    final harness = await _threePages(tester);
    final page = tester.element(find.text('album 3'));

    closeTopPage(harness.container);
    Navigator.of(page).pop();
    await harness.show();

    expect(harness.state.pages, [albumDestination(1), albumDestination(2)]);
    expect(find.text('album 2'), findsOneWidget);
  });

  testWidgets('a page opened together with a return to the root stays when '
      'the old pages have gone', (tester) async {
    final harness = await _threePages(tester);

    harness.commands
      ..popToRoot(ShellTab.home)
      ..open(const OpenSettings());
    await harness.show();

    expect(harness.state.pages, [const OpenSettings()]);
    expect(harness.isShown(const OpenSettings()), isTrue);
    for (var id = 1; id <= 3; id++) {
      expect(find.text('album $id', skipOffstage: false), findsNothing);
    }
  });
}
