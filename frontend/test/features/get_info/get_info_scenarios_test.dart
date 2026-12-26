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

  for (final (name, shown) in const [
    (
      'get_info_edit',
      [
        ['Edit', 'Night Drive'],
        ['Save', 'Night Drive'],
        ['Save', 'Night Drive II'],
        ['Save', 'Night Drive II', 'Discard your changes?'],
        ['Edit', 'Night Drive'],
      ],
    ),
    (
      'get_info_save',
      [
        ['Edit', 'Night Drive'],
        ['Save', 'Night Drive II'],
        ['Save', 'Night Drive II', 'Update the master file on the server?'],
        ['Edit', 'Night Drive II', 'Saved'],
      ],
    ),
    (
      'get_info_offline',
      [
        ['Edit', 'Night Drive'],
        ['Edit', 'Night Drive II', 'Saved — will sync when online'],
      ],
    ),
    (
      'get_info_gone',
      [
        ['Edit', 'Night Drive'],
        ['This track is no longer in your library.'],
      ],
    ),
  ]) {
    testWidgets('the scripted run "$name" shows its page at each step', (
      tester,
    ) async {
      expect(await _shotsOf(tester, name), shown);
    });
  }
}

/// Edit or Save, the title, and the sentences on the screen, at each picture of
/// the scripted run [name].
Future<List<List<String>>> _shotsOf(WidgetTester tester, String name) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = compactWindow;
  addTearDown(tester.view.reset);
  final shots = <List<String>>[];
  final probe = ScenarioProbe(tester);
  probe.onLine = (line) {
    if (line.startsWith('SCENARIO_SHOT ')) shots.add(_shown(tester));
  };
  probe.run([name], allScenarios());
  await probe.pumpToEnd();
  expect(probe.lines.last, scenarioDoneLine);
  return shots;
}

List<String> _shown(WidgetTester tester) {
  final title = fieldLabelled('Title');
  return [
    for (final label in const ['Edit', 'Save'])
      if (buttonNamed(label).evaluate().isNotEmpty) label,
    if (title.evaluate().isNotEmpty) shownIn(tester, title),
    for (final sentence in const [
      'Discard your changes?',
      'Update the master file on the server?',
      'Saved',
      'Saved — will sync when online',
      'This track is no longer in your library.',
    ])
      if (find.bySemanticsLabel(sentence).evaluate().isNotEmpty) sentence,
  ];
}
