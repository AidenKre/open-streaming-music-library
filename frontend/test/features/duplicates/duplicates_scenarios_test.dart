import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/duplicates/duplicates.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/ui/design/button.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';
import '../../ui/design/buttons.dart' show buttonNamed;
import '../../ui/design/print_piece.dart' show targetsOf;
import 'view/duplicates_page_stage.dart' show compactWindow;

void main() {
  setUpAll(loadAppFonts);

  _runTests();
  _deletingTests();
}

/// What [look] sees at each picture of the scripted run [name].
Future<List<T>> _shotsOf<T>(
  WidgetTester tester,
  String name,
  T Function() look,
) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = compactWindow;
  addTearDown(tester.view.reset);
  final seen = <T>[];
  final probe = ScenarioProbe(tester);
  probe.onLine = (line) {
    if (line.startsWith('SCENARIO_SHOT ')) seen.add(look());
  };

  probe.run([name], allScenarios());
  await probe.pumpToEnd();

  expect(probe.lines.last, scenarioDoneLine);
  return seen;
}

void _runTests() {
  testWidgets('the scripted run "duplicates" goes through the pairs, sets one '
      'aside and restores it', (tester) async {
    expect(
      await _shotsOf(tester, 'duplicates', () => _pairLine(tester)),
      const [
        'Pair 1 of 2 · Halcyon Pier',
        'Pair 1 of 2 · Halcyon Pier, playing',
        'Pair 2 of 2 · Lantern Coast',
        'Pair 1 of 1 · Halcyon Pier',
        'Pair 1 of 1 · Lantern Coast',
        'No dismissed pairs',
      ],
    );
  });
}

String _pairLine(WidgetTester tester) {
  final page = find.byType(DuplicatesPage);
  // A long name puts the line about the pair in two rows.
  final line = [
    for (final text in tester.widgetList<Text>(
      find.descendant(of: page, matching: find.byType(Text)),
    ))
      if (text.data case final data?
          when data.startsWith('Pair ') || data == 'No dismissed pairs')
        data,
  ].single;
  final isPlaying = targetsOf(
    tester,
    page,
  ).any((target) => target.name.startsWith('button Pause copy'));
  return isPlaying ? '$line, playing' : line;
}

void _deletingTests() {
  testWidgets('the scripted run "duplicates_deleting" turns Delete off on both '
      'copies once a deletion is handed over', (tester) async {
    expect(
      await _shotsOf(
        tester,
        'duplicates_deleting',
        () => [
          for (final button in tester.widgetList<Button>(
            buttonNamed('Delete this copy'),
          ))
            button.enabled ? 'on' : 'off',
          '${find.text('Sending to the server').evaluate().length}',
        ].join(' '),
      ),
      const ['on on 0', 'off off 2'],
    );
  });
}
