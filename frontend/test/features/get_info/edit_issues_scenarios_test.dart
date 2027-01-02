import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';
import 'view/get_info_page_stage.dart' show compactWindow;

void main() {
  setUpAll(loadAppFonts);

  _runTests();
}

/// The name of the sheet, what it lists or asks, and its buttons.
String _shown(WidgetTester tester) {
  if (find.byType(Sheet).evaluate().isEmpty) return 'the page';
  final sheet = tester.widget<Sheet>(find.byType(Sheet));
  final buttons = {
    for (final button in tester.widgetList<Button>(
      find.descendant(of: find.byType(Sheet), matching: find.byType(Button)),
    ))
      button.label,
  };
  return '${sheet.name}: ${buttons.join(', ')}';
}

void _runTests() {
  for (final (name, shown) in const [
    (
      'edit_conflict',
      [
        'the page',
        'Edit conflict: Decide later, Take server, Keep mine',
        'Edits to review: Close',
        'the page',
      ],
    ),
    (
      'edit_issues',
      [
        'the page',
        'Edits to review: Keep mine, Take server, Review, Dismiss, Try again, '
            'Decide later',
        'Merge two artists?: Decide later, Discard rename, Merge artists',
        'Edits to review: Keep mine, Take server, Dismiss, Try again, '
            'Decide later',
        'Edits to review: Keep mine, Take server, Try again, Decide later',
        'Edit conflict: Decide later, Take server, Keep mine',
        'the page',
      ],
    ),
    (
      'edit_rename',
      [
        'the page',
        'Rename this artist?: Decide later, Discard rename, Rename artist',
        'Edits to review: Close',
      ],
    ),
  ]) {
    testWidgets('the scripted run "$name" shows the sheet at each step', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        // So high that all rows of the list are built.
        ..physicalSize = compactWindow * 2;
      addTearDown(tester.view.reset);
      final shots = <String>[];
      final probe = ScenarioProbe(tester);
      probe.onLine = (line) {
        if (line.startsWith('SCENARIO_SHOT ')) shots.add(_shown(tester));
      };
      probe.run([name], allScenarios());
      await probe.pumpToEnd();
      expect(probe.lines.last, scenarioDoneLine);
      expect(shots, shown);
    });
  }
}
