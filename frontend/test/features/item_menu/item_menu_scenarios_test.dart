import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/menu.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/sheet.dart';
import 'package:frontend/ui/design/toast.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../scenarios/scenario_harness.dart';
import '../../ui/design/panel_stage.dart';

void main() {
  _runTests();
}

/// What is on the screen: the name of a menu and how many of its actions are
/// off, a question, or the first line of a toast.
String _shown(WidgetTester tester) {
  if (find.byType(Sheet).evaluate().isNotEmpty) {
    final page = tester.element(find.byType(PageTemplate));
    expect(
      PageFrameScope.panelAreaOf(page).isPlayerCovered.value,
      isTrue,
      reason: 'the menu is in the panel area of the frame',
    );
    final actions = [
      for (final item in tester.widget<MenuItems>(find.byType(MenuItems)).items)
        ...switch (item) {
          MenuAction() => [item],
          MenuSplit(:final left, :final right) => [left, right],
          _ => const <MenuAction>[],
        },
    ];
    final off = actions.where((it) => it.disabledBecause != null).length;
    final deletes = actions.any((it) => it.isDestructive);
    return '${spokenOnOpening()}, $off off${deletes ? ', deletes' : ''}';
  }
  if (find.byType(Dialog).evaluate().isNotEmpty) return spokenOnOpening()!;
  final toasts = tester.widgetList<Toast>(find.byType(Toast));
  return toasts.isEmpty ? 'the page' : toasts.single.title;
}

/// Runs the scenario [name] to its end and returns what each shot has.
Future<List<String>> _run(WidgetTester tester, String name) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = compactWindow;
  addTearDown(tester.view.reset);
  final shown = <String>[];
  final probe = ScenarioProbe(tester);
  probe.onLine = (line) {
    if (line.startsWith('SCENARIO_SHOT ')) shown.add(_shown(tester));
  };
  probe.run([name], allScenarios());
  await probe.pumpToEnd();
  expect(probe.lines.last, scenarioDoneLine);
  return shown;
}

void _runTests() {
  group("the scenario, through the switch's opener,", () {
    testWidgets('shows the menu of every kind of item', (tester) async {
      expect(await _run(tester, 'item_menu_kinds'), [
        'Glass Harbour, 0 off, deletes',
        'Paper Hearts, 0 off, deletes',
        'Mira Velde, 0 off, deletes',
        'Glass Harbour, 0 off, deletes',
        'Glass Harbour, 1 off, deletes',
        'Static Bloom, 0 off',
        'Tidewater, 0 off, deletes',
      ]);
    });

    testWidgets(
      'deletes the downloads of an album, takes it out of the library '
      'and plays a track next',
      (tester) async {
        expect(await _run(tester, 'item_menu_actions'), [
          'Paper Hearts, 0 off, deletes',
          'Delete 3 downloads?',
          'the page',
          'Paper Hearts, 0 off',
          'the page',
          'Glass Harbour, 0 off, deletes',
          '“Glass Harbour” plays next.',
        ]);
      },
    );

    testWidgets('shows what is off offline', (tester) async {
      expect(await _run(tester, 'item_menu_offline'), [
        'Paper Hearts, 0 off, deletes',
        'Static Bloom, 5 off, deletes',
      ]);
    });

    testWidgets('opens over a page with a title as large as that of a page', (
      tester,
    ) async {
      await _run(tester, 'item_menu_offline');

      final title = find.descendant(
        of: find.byType(PageTemplate),
        matching: find.byType(Display),
      );
      expect(tester.widget<Display>(title).step, OsmlType.displayCompact);
    });
  });
}
