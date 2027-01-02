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

/// The first two artists or albums on the screen, the menu that is open, or
/// what the page says without any.
String _shown(WidgetTester tester) {
  if (find.byType(Sheet).evaluate().isNotEmpty) {
    return 'the menu of ${spokenOnOpening()}';
  }
  final spoken = spokenLabels(tester);
  final rows = spoken.where((it) => RegExp('^(Artist|Album), ').hasMatch(it));
  return rows.isEmpty
      ? spoken.firstWhere((it) => it.startsWith('No '))
      : rows.take(2).join('; ');
}

/// What the page shows at each shot of the scenario [name].
Future<List<String>> _shots(WidgetTester tester, String name) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = compactWindow;
  addTearDown(tester.view.reset);
  final shots = <String>[];
  final probe = ScenarioProbe(tester);
  probe.onLine = (line) {
    if (line.startsWith('SCENARIO_SHOT ')) shots.add(_shown(tester));
  };
  probe.run([name], allScenarios());
  await probe.pumpToEnd();
  expect(probe.lines.last, scenarioDoneLine);
  return shots;
}

void _runTests() {
  for (final (name, shots) in [
    (
      'recently_added_page',
      [
        'Artist, Mira Velde, today; Artist, Halcyon Pier, yesterday',
        'Album, White Room, Mira Velde, today; '
            'Album, Signal Fires, Halcyon Pier, yesterday',
        startsWith('Album, Cinder Road, Oda Brink, '),
        'the menu of Cinder Road',
      ],
    ),
    (
      'recently_added_downloaded',
      [
        startsWith('Artist, '),
        'No downloaded singles',
        'Artist, Mira Velde, today; Artist, Halcyon Pier, yesterday',
      ],
    ),
    ('recently_added_offline', [startsWith('Artist, '), startsWith('Album, ')]),
  ]) {
    testWidgets('the scripted run $name shows what it presses for', (
      tester,
    ) async {
      expect(await _shots(tester, name), shots);
    });
  }
}
