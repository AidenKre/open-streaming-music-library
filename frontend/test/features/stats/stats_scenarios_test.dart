import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';
import 'view/stats_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _runTests();
}

/// Which of [texts] are on the page at each shot of the scenario [name].
Future<List<List<String>>> _shots(
  WidgetTester tester,
  String name,
  List<String> texts,
) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = compactWindow;
  addTearDown(tester.view.reset);
  final shots = <List<String>>[];
  final probe = ScenarioProbe(tester);
  probe.onLine = (line) {
    if (!line.startsWith('SCENARIO_SHOT ')) return;
    final words = wordsOnPage(tester);
    shots.add([
      for (final text in texts)
        if (words.contains(text)) text,
    ]);
  };
  probe.run([name], allScenarios());
  await probe.pumpToEnd();
  expect(probe.lines.last, scenarioDoneLine);
  return shots;
}

void _runTests() {
  testWidgets('the scripted run goes through the periods of every frame', (
    tester,
  ) async {
    expect(
      await _shots(tester, 'stats_periods', const [
        'December 2026',
        'Thu 3 Dec 2026',
        'Tue 1 Dec 2026',
        '2025',
        'Since 14 Mar 2024',
        // The listening time of each.
        '0 H 36 M',
        '2 H 3 M',
        '6 H 23 M',
        '13 D 22 H',
        '32 D 2 H',
      ]),
      const [
        ['December 2026'],
        ['Thu 3 Dec 2026', '0 H 36 M'],
        ['Tue 1 Dec 2026', '2 H 3 M'],
        ['6 H 23 M'],
        ['2025', '13 D 22 H'],
        ['Since 14 Mar 2024', '32 D 2 H'],
      ],
    );
  });

  for (final (name, texts, shown) in const [
    (
      'stats_none',
      ['Play music to start building your listening', 'UNIQUE TRACKS'],
      [
        ['Play music to start building your listening'],
      ],
    ),
    (
      'stats_failed',
      ['TRY AGAIN', 'UNIQUE TRACKS'],
      [
        ['TRY AGAIN'],
        ['UNIQUE TRACKS'],
      ],
    ),
    (
      'stats_sync',
      [SyncFailedLine.sentence, 'UNIQUE TRACKS'],
      [
        ['UNIQUE TRACKS'],
        [SyncFailedLine.sentence, 'UNIQUE TRACKS'],
        ['UNIQUE TRACKS'],
      ],
    ),
    (
      'stats_offline',
      ['2 listens from this device are not uploaded', 'UNIQUE TRACKS'],
      [
        ['2 listens from this device are not uploaded', 'UNIQUE TRACKS'],
      ],
    ),
  ]) {
    testWidgets('the scripted run "$name" shows its state at each step', (
      tester,
    ) async {
      expect(await _shots(tester, name, texts), shown);
    });
  }
}
