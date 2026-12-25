import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';
import '../../ui/design/page_stage.dart' show compactWindow;

void main() {
  setUpAll(loadAppFonts);

  _manageTests();
  _deletionsTests();
}

/// Which of [texts] are on the screen at each picture of the scripted run
/// [name].
Future<List<List<String>>> _shotsOf(
  WidgetTester tester,
  String name,
  List<String> texts,
) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = compactWindow;
  addTearDown(tester.view.reset);
  final seen = <List<String>>[];
  final probe = ScenarioProbe(tester);
  probe.onLine = (line) {
    if (!line.startsWith('SCENARIO_SHOT ')) return;
    seen.add([
      for (final text in texts)
        if (find.text(text).hitTestable().evaluate().isNotEmpty) text,
    ]);
  };

  probe.run([name], allScenarios());
  await probe.pumpToEnd();

  expect(probe.lines.last, scenarioDoneLine);
  return seen;
}

void _manageTests() => group('the scripted run', () {
  testWidgets('"manage_library" searches, picks, clears and reviews', (
    tester,
  ) async {
    expect(
      await _shotsOf(tester, 'manage_library', const [
        'Salt Line',
        'No results for “quasar”.',
        '3 selected',
        'Delete 3 tracks from the server permanently',
      ]),
      const [
        ['Salt Line'],
        ['Salt Line'],
        ['No results for “quasar”.'],
        ['Salt Line'],
        ['Salt Line', '3 selected'],
        ['Salt Line'],
        ['Salt Line', '3 selected'],
        ['Delete 3 tracks from the server permanently'],
      ],
    );
  });

  testWidgets('"manage_library_turned_off" says why nothing can be deleted, '
      'and still opens the history', (tester) async {
    expect(
      await _shotsOf(tester, 'manage_library_turned_off', const [
        'Server deletion is turned off on this server.',
        '3 selected',
        '5 receipts',
      ]),
      const [
        ['Server deletion is turned off on this server.', '3 selected'],
        ['5 receipts'],
      ],
    );
  });
});

void _deletionsTests() => group('the scripted run', () {
  testWidgets('"deletions" opens a receipt, closes it and reads the older '
      'ones', (tester) async {
    expect(
      await _shotsOf(tester, 'deletions', const [
        '1 running  ·  5 receipts',
        '1 running  ·  6 receipts',
        'Distant Road',
      ]),
      const [
        ['1 running  ·  5 receipts'],
        ['1 running  ·  5 receipts', 'Distant Road'],
        ['1 running  ·  5 receipts'],
        ['1 running  ·  6 receipts'],
      ],
    );
  });

  testWidgets('"deletions_attention" dismisses one and reads a receipt the '
      'second time, and "deletions_empty" has none', (tester) async {
    expect(
      await _shotsOf(tester, 'deletions_attention', const [
        'The server refused the request  ·  1 track',
        "Couldn't load the tracks of this deletion.",
      ]),
      const [
        ['The server refused the request  ·  1 track'],
        ['The server refused the request  ·  1 track'],
        [
          'The server refused the request  ·  1 track',
          "Couldn't load the tracks of this deletion.",
        ],
        ['The server refused the request  ·  1 track'],
      ],
    );
    expect(
      await _shotsOf(tester, 'deletions_empty', const ['No deletions yet.']),
      const [
        ['No deletions yet.'],
      ],
    );
  });
});
