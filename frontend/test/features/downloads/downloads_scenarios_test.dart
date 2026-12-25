import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';
import 'view/downloads_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _runTests();
}

void _runTests() {
  for (final (name, shown) in const [
    (
      'downloads',
      [
        '3 active · 8 queued · 192 kbps',
        '3 active · 7 queued · 192 kbps',
        '3 active · 1 queued · 192 kbps',
        '3 active · 2 queued · 192 kbps',
        '3 active · 2 queued · 192 kbps',
      ],
    ),
    ('downloads_offline', ['3 active · 8 queued · 192 kbps']),
    ('downloads_empty', ['0 active · 0 queued · 192 kbps']),
  ]) {
    testWidgets('the scripted run "$name" shows its downloads at each step', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = compactWindow;
      addTearDown(tester.view.reset);
      final seen = <String>[];
      final probe = ScenarioProbe(tester);
      probe.onLine = (line) {
        if (line.startsWith('SCENARIO_SHOT ')) seen.add(numbersOn(tester));
      };

      probe.run([name], allScenarios());
      await probe.pumpToEnd();

      expect(probe.lines.last, scenarioDoneLine);
      expect(seen, shown);
    });
  }
}
