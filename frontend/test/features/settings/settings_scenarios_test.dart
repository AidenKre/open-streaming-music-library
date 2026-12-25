import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';
import '../../ui/design/page_stage.dart' show compactWindow;

void main() {
  setUpAll(loadAppFonts);

  _runTests();
}

/// Those of a few texts that the screen shows, each once.
String _shown() => [
  for (final text in const [
    'Notify about changes',
    'On',
    'Off',
    'Rediscover',
    'No setting matches “echo”.',
    'Original (FLAC)',
  ])
    if (find.textContaining(text).hitTestable().evaluate().isNotEmpty) text,
].join(', ');

void _runTests() {
  testWidgets(
    'the scripted run turns a switch off, searches twice, empties the '
    'field and opens a choice',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = compactWindow;
      addTearDown(tester.view.reset);
      final shown = <String>[];
      final probe = ScenarioProbe(tester);
      probe.onLine = (line) {
        if (line.startsWith('SCENARIO_SHOT ')) shown.add(_shown());
      };

      probe.run(['settings'], allScenarios());
      await probe.pumpToEnd();

      expect(probe.lines.last, scenarioDoneLine);
      expect(shown, [
        'Notify about changes, On, Rediscover',
        'Notify about changes, On, Off, Rediscover',
        'Notify about changes, On, Off',
        'No setting matches “echo”.',
        'Notify about changes, On, Off, Rediscover',
        'Original (FLAC)',
      ]);
    },
  );
}
