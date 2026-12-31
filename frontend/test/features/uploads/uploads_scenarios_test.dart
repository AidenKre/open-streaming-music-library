import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/ui/common/job_row.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';
import 'view/uploads_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _listTests();
  _sentenceTests();
  _cancelTests();
  _folderTests();
  _archiveTests();
}

/// What [look] sees at each picture of the scripted run [name], in a window
/// that shows every row.
Future<List<T>> _shotsOf<T>(
  WidgetTester tester,
  String name,
  T Function() look,
) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(390, 3000);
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

/// The files in the list, from its top.
List<String> _filesOn(WidgetTester tester) => [
  for (final row in tester.widgetList<JobRow>(find.byType(JobRow)))
    row.title.split('.').first,
];

void _listTests() {
  testWidgets('the scripted run "uploads" shows its files at each step, and to '
      'keep the app open until the last one was sent', (tester) async {
    expect(
      await _shotsOf(
        tester,
        'uploads',
        () => (
          files: _filesOn(tester).join(', '),
          keepsOpen: linesWith(tester, 'Keep the app open') == 1,
          leftOut: linesWith(tester, '1 file was left out') == 1,
        ),
      ),
      const [
        (
          files:
              'Still Air, Open Light, Lantern Bus, Late Rain, Winter Gate, '
              'Low Hour, Copper Sky',
          keepsOpen: true,
          leftOut: false,
        ),
        (files: 'Late Rain', keepsOpen: true, leftOut: false),
        (
          files:
              'Still Air, Open Light, Lantern Bus, Late Rain, Winter Gate, '
              'Low Hour, Copper Sky',
          keepsOpen: true,
          leftOut: false,
        ),
        (
          files:
              'Still Air, Open Light, Lantern Bus, Late Rain, Winter Gate, '
              'Copper Sky',
          keepsOpen: true,
          leftOut: false,
        ),
        (
          files:
              'Slow Tide, Still Air, Open Light, Lantern Bus, Late Rain, '
              'Winter Gate, Copper Sky',
          keepsOpen: true,
          leftOut: true,
        ),
        (
          files:
              'Slow Tide, Still Air, Open Light, Lantern Bus, Late Rain, '
              'Winter Gate, Copper Sky',
          keepsOpen: false,
          leftOut: true,
        ),
      ],
    );
  });
}

void _sentenceTests() {
  for (final (name, shown) in const [
    ('uploads_states', ['Checking']),
    ('uploads_offline', ['Unavailable while offline']),
    ('uploads_busy', ['The server is busy.']),
    ('uploads_elsewhere', ['Uploading from another device']),
    ('uploads_empty', ['No uploads yet.']),
    (
      'uploads_unreadable',
      ["Couldn't read the list of uploads on this device.", 'Late Rain.mp3'],
    ),
  ]) {
    testWidgets('the scripted run "$name" says how its uploads stand', (
      tester,
    ) async {
      final texts = await _shotsOf(tester, name, () => uploadsText(tester));
      expect(texts, [for (final text in shown) contains(text)]);
    });
  }
}

void _cancelTests() {
  testWidgets('the scripted run "uploads_cancel" asks with the number of files '
      'that end, which falls with each one sent', (tester) async {
    int? asked() {
      final words = find.descendant(
        of: find.byType(Dialog),
        matching: find.textContaining(RegExp(r'\d+ files?')),
      );
      if (words.evaluate().isEmpty) return null;
      final text = tester.widget<Text>(words).data!;
      return int.parse(RegExp(r'\d+').firstMatch(text)![0]!);
    }

    expect(await _shotsOf(tester, 'uploads_cancel', asked), [null, 3, 2, null]);
  });
}

void _folderTests() {
  testWidgets('the scripted run "uploads_folder" reads a folder, asks about it '
      'and uploads it', (tester) async {
    expect(
      await _shotsOf(
        tester,
        'uploads_folder',
        () => [
          linesWith(tester, 'Looking for audio files'),
          find.byType(Sheet).evaluate().length,
          _filesOn(tester),
        ],
      ),
      [
        [0, 0, <String>[]],
        [1, 0, <String>[]],
        [0, 1, <String>[]],
        [
          0,
          0,
          ['Still Air', 'Open Light'],
        ],
      ],
    );
  });
}

void _archiveTests() {
  testWidgets('the scripted run "uploads_zip" lists the files of an archive '
      'once they can be read', (tester) async {
    expect(await _shotsOf(tester, 'uploads_zip', () => _filesOn(tester)), [
      isEmpty,
      ['Late Rain', 'Low Hour', 'Copper Sky'],
    ]);
  });
}
