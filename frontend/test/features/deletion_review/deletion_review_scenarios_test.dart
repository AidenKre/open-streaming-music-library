import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/sheet.dart';
import 'package:frontend/ui/design/text_field.dart';
import 'package:frontend/ui/design/toast.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../scenarios/scenario_harness.dart';
import '../../ui/design/buttons.dart';
import '../../ui/design/panel_stage.dart' show compactWindow;

void main() {
  _runTests();
}

/// What is on the screen: what the review asks and answers, or a toast.
String _shown(WidgetTester tester) {
  if (find.byType(Sheet).evaluate().isEmpty) {
    final toasts = tester.widgetList<Toast>(find.byType(Toast));
    return toasts.isEmpty ? 'the page' : toasts.single.title;
  }
  final field = tester.widgetList<TextField>(find.byType(TextField));
  final delete = tester.widget<Button>(buttonNamed('Delete permanently'));
  return [
    for (final it in field) it.error ?? '${it.label}: "${it.text}"',
    if (buttonNamed('Refresh').evaluate().isNotEmpty) 'can refresh',
    delete.enabled ? 'can delete' : 'cannot delete',
  ].join(', ');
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
    testWidgets('hands over the deletion of one track', (tester) async {
      expect(await _run(tester, 'deletion_one'), [
        'can delete',
        'Deleting 1 track from the server.',
      ]);
    });

    testWidgets('hands over that of several with the right number', (
      tester,
    ) async {
      expect(await _run(tester, 'deletion_several'), [
        'can refresh, cannot delete',
        'Type 3 to confirm: "", cannot delete',
        'This review has 3 tracks., cannot delete',
        'Type 2 to confirm: "", cannot delete',
        'Type 2 to confirm: "2", can delete',
        'Deleting 2 tracks from the server.',
      ]);
    });

    testWidgets('opens over a page with a title as large as that of a page', (
      tester,
    ) async {
      await _run(tester, 'deletion_one');

      final title = find.descendant(
        of: find.byType(PageTemplate),
        matching: find.byType(Display),
      );
      expect(tester.widget<Display>(title).step, OsmlType.displayCompact);
    });
  });
}
