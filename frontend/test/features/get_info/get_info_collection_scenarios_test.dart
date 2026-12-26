import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/text_fields.dart';
import '../../scenarios/scenario_harness.dart';
import '../../ui/common/tag_form_stage.dart' show fieldLabelled;
import '../../ui/design/buttons.dart' show buttonNamed;
import 'view/get_info_page_stage.dart' show compactWindow;

void main() {
  setUpAll(loadAppFonts);

  _runTests();
}

void _runTests() {
  for (final (name, label, shown) in const [
    (
      'get_info_album',
      'Genre',
      [
        ['Edit', ''],
        ['Save', 'Ambient'],
        ['Edit', 'Ambient', 'Saved'],
      ],
    ),
    (
      'get_info_merge',
      'Name',
      [
        ['Edit', 'Mira Velde'],
        ['Save', 'Halcyon Pier'],
        ['Save', 'Halcyon Pier', 'Merge two artists?'],
        ['Edit', 'Halcyon Pier', 'Saved'],
      ],
    ),
  ]) {
    testWidgets('the scripted run "$name" shows its page at each step', (
      tester,
    ) async {
      expect(await _shotsOf(tester, name, label), shown);
    });
  }
}

/// Edit or Save, the field [label], and the sentences on the screen, at each
/// picture of the scripted run [name].
Future<List<List<String>>> _shotsOf(
  WidgetTester tester,
  String name,
  String label,
) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = compactWindow;
  addTearDown(tester.view.reset);
  final shots = <List<String>>[];
  final probe = ScenarioProbe(tester);
  probe.onLine = (line) {
    if (line.startsWith('SCENARIO_SHOT ')) shots.add(_shown(tester, label));
  };
  probe.run([name], allScenarios());
  await probe.pumpToEnd();
  expect(probe.lines.last, scenarioDoneLine);
  return shots;
}

List<String> _shown(WidgetTester tester, String label) {
  final field = fieldLabelled(label);
  return [
    for (final name in const ['Edit', 'Save'])
      if (buttonNamed(name).evaluate().isNotEmpty) name,
    if (field.evaluate().isNotEmpty) shownIn(tester, field),
    for (final sentence in const ['Merge two artists?', 'Saved'])
      if (find.bySemanticsLabel(sentence).evaluate().isNotEmpty) sentence,
  ];
}
