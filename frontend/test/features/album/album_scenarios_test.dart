import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import '../../scenarios/scenario_harness.dart';
import '../../ui/design/panel_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _runTests();
}

/// The name of the menu on the screen, or what is said of the tracks that play.
String _shown(WidgetTester tester) => find.byType(Sheet).evaluate().isNotEmpty
    ? 'the menu of ${spokenOnOpening()}'
    : spokenLabels(
        tester,
      ).where((label) => label.contains('Playing')).join('; ');

void _runTests() {
  testWidgets('the scripted run opens the menu of a track and starts another '
      'one', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = compactWindow;
    addTearDown(tester.view.reset);
    final shown = <String>[];
    final probe = ScenarioProbe(tester);
    probe.onLine = (line) {
      if (line.startsWith('SCENARIO_SHOT ')) shown.add(_shown(tester));
    };

    probe.run(['album_row'], allScenarios());
    await probe.pumpToEnd();

    expect(probe.lines.last, scenarioDoneLine);
    expect(shown, [
      '2, Night Drive, 4:12, Playing',
      'the menu of Soft Moon',
      '1, Salt Line, 3:21, Playing',
    ]);
  });
}
