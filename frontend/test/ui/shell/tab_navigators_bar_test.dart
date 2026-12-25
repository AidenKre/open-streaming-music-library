import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';

import '../../helpers/album_destination.dart';
import 'tab_navigators_harness.dart';

/// Whose bar stands below the tabs: that of the page in view, or none.
void main() {
  _popupTests();
  _reopenedTests();
  _manyStepsTests();
}

/// A page that has a bar with the words of [bar] while there are any.
class _BarPage extends StatelessWidget {
  const _BarPage(this.name, this.bar);

  final String name;
  final ValueNotifier<String?> bar;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: bar,
    builder: (_, words, page) =>
        PageBottomSlot(slot: words == null ? null : Text(words), child: page!),
    child: Text(name),
  );
}

ValueNotifier<String?> _bar(String? words) {
  final bar = ValueNotifier(words);
  addTearDown(bar.dispose);
  return bar;
}

void _popupTests() {
  testWidgets('a page without a bar takes that of the page below away until it '
      'is closed, and a sheet on the same navigator leaves it', (tester) async {
    final harness = TabsHarness(
      tester,
      pages: {
        albumDestination(2): _BarPage('lower', _bar('lower bar')),
        albumDestination(1): _BarPage('upper', _bar(null)),
      },
    );
    harness.commands.open(albumDestination(2));
    await harness.show();
    expect(harness.bar, 'lower bar');

    harness.commands.open(albumDestination(1));
    await tester.pump();
    expect(harness.bar, isNull);
    await harness.show();
    expect(harness.bar, isNull);

    harness.commands.close(harness.state.openPagesOf(ShellTab.home).last);
    await tester.pump();
    expect(harness.bar, 'lower bar');
    await harness.show();

    final lower = tester.element(find.text('lower'));
    unawaited(
      showModalBottomSheet<void>(
        context: lower,
        builder: (_) => const Text('a sheet'),
      ),
    );
    await harness.show();
    expect(find.text('a sheet'), findsOneWidget);
    expect(harness.bar, 'lower bar');
  });
}

/// Has a bar from the first press on it.
class _PressedPage extends StatefulWidget {
  const _PressedPage();

  @override
  State<_PressedPage> createState() => _PressedPageState();
}

class _PressedPageState extends State<_PressedPage> {
  bool _isPressed = false;

  @override
  Widget build(BuildContext context) => PageBottomSlot(
    slot: _isPressed ? const Text('pressed bar') : null,
    child: GestureDetector(
      onTap: () => setState(() => _isPressed = true),
      child: const Text('press'),
    ),
  );
}

void _reopenedTests() {
  testWidgets('a page that is opened again while it slides out has no bar of '
      'the closed one', (tester) async {
    final harness = TabsHarness(
      tester,
      pages: {albumDestination(1): const _PressedPage()},
    );
    harness.commands.open(albumDestination(1));
    await harness.show();
    await tester.tap(find.text('press'));
    await tester.pump();
    expect(harness.bar, 'pressed bar');

    harness.commands.close(harness.state.openPagesOf(ShellTab.home).last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    harness.commands.open(albumDestination(1));
    await tester.pump();
    expect(find.text('press', skipOffstage: false), findsNWidgets(2));
    expect(harness.bar, isNull);
    await harness.show();
    expect(harness.bar, isNull);
  });
}

void _manyStepsTests() {
  testWidgets('over many steps the bar is that of the top page of the shown '
      'tab, in the frame of each step', (tester) async {
    final random = Random(11);
    const tabs = [ShellTab.home, ShellTab.library, ShellTab.search];
    final pages = <Destination, Widget>{};
    final roots = <ShellTab, _BarPage>{
      for (final tab in tabs) tab: _BarPage(tab.name, _bar(null)),
    };
    // Search is built only while it is shown.
    final harness = TabsHarness(
      tester,
      mountedTabs: {ShellTab.home, ShellTab.library},
      roots: roots,
      pages: pages,
    );
    await harness.show();
    final open = {
      for (final tab in tabs) tab: [roots[tab]!],
    };
    var shown = ShellTab.home;

    for (var step = 0; step < 200; step++) {
      switch (random.nextInt(5)) {
        case 0:
          shown = tabs[random.nextInt(3)];
          harness.commands.selectTab(shown);
        case 1 when open[shown]!.length < 4:
          final page = _BarPage(
            'page $step',
            _bar(random.nextBool() ? 'opened at $step' : null),
          );
          pages[albumDestination(1000 - step)] = page;
          open[shown]!.add(page);
          harness.commands.open(albumDestination(1000 - step));
        case 2:
          final tab = tabs[random.nextInt(3)];
          if (harness.state.openPagesOf(tab).lastOrNull case final page?) {
            open[tab]!.removeLast();
            harness.commands.close(page);
          }
        default:
          final built = open[tabs[random.nextInt(3)]]!;
          built[random.nextInt(built.length)].bar.value = random.nextBool()
              ? 'changed at $step'
              : null;
      }
      await tester.pump();
      expect(harness.bar, open[shown]!.last.bar.value, reason: 'step $step');
      // Else what slides out is still there in the steps that follow.
      if (random.nextBool()) await tester.pumpAndSettle();
      expect(harness.bar, open[shown]!.last.bar.value, reason: 'step $step');
    }
  });
}
