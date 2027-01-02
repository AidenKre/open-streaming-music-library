import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/text_fields.dart';
import '../../scenarios/scenario_harness.dart';
import '../../ui/common/tag_form_stage.dart' show fieldLabelled;
import 'view/upload_review_page_stage.dart' show compactWindow;

void main() {
  setUpAll(loadAppFonts);

  _runTests();
}

void _runTests() {
  for (final (name, shown) in const [
    (
      'upload_review_import',
      [
        ['Late Rain'],
        ['Late Rain II'],
        ['Late Rain II', 'Pause this file'],
        ['Low Hour'],
        ['Late Rain II', '“low-hour.flac” was imported'],
      ],
    ),
    (
      'upload_review_duplicates',
      [
        ['Late Rain'],
        ['Late Rain', 'It will be imported as a separate track.'],
        [
          'Late Rain',
          'It will be imported as a separate track.',
          'Both files will be imported.',
        ],
      ],
    ),
    (
      'upload_review_failed',
      [
        ["Couldn't load the files to review."],
        ['Late Rain'],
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

/// The title of the file and the sentences on the screen, at each picture of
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
    if (title.evaluate().isNotEmpty) shownIn(tester, title),
    for (final sentence in const [
      'It will be imported as a separate track.',
      'Both files will be imported.',
      '“low-hour.flac” was imported',
      "Couldn't load the files to review.",
      'Pause this file',
    ])
      if (find.bySemanticsLabel(sentence).evaluate().isNotEmpty) sentence,
  ];
}
