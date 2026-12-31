import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';
import '../../ui/design/buttons.dart' show buttonNamed;
import 'view/downloads_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _runTests();
  _changedTests();
  _qualityTests();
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
    (
      'downloads_changed_offline',
      ['0 active · 0 queued · 192 kbps', '0 active · 0 queued · 192 kbps'],
    ),
  ]) {
    testWidgets('the scripted run "$name" shows its downloads at each step', (
      tester,
    ) async {
      expect(await _shotsOf(tester, name, () => numbersOn(tester)), shown);
    });
  }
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

void _changedTests() {
  testWidgets('the scripted run "downloads_changed" reviews the changed '
      'downloads down to the last one', (tester) async {
    int count(String label) => find
        .descendant(of: find.byType(Sheet), matching: buttonNamed(label))
        .evaluate()
        .length;
    expect(
      await _shotsOf(
        tester,
        'downloads_changed',
        () => (
          redownloads: count('Re-download'),
          dismisses: count('Dismiss'),
          requested: find
              .textContaining('New download requested')
              .evaluate()
              .length,
          isEmpty: find.text('Nothing to review').evaluate().isNotEmpty,
        ),
      ),
      const [
        (redownloads: 0, dismisses: 0, requested: 0, isEmpty: false),
        (redownloads: 3, dismisses: 3, requested: 0, isEmpty: false),
        (redownloads: 3, dismisses: 3, requested: 1, isEmpty: false),
        (redownloads: 2, dismisses: 2, requested: 1, isEmpty: false),
        (redownloads: 0, dismisses: 0, requested: 0, isEmpty: true),
      ],
    );
  });

  testWidgets('the scripted run "downloads_in_settings" follows the room and '
      'then opens the Downloads page', (tester) async {
    bool shows(String text) =>
        find.text(text).hitTestable().evaluate().isNotEmpty;
    expect(
      await _shotsOf(
        tester,
        'downloads_in_settings',
        () => [
          for (final text in const [
            '347 MB of 32 GB',
            '352 MB of 32 GB',
            'Manage downloads',
            noDownloadsMessage,
          ])
            if (shows(text)) text,
        ],
      ),
      const [
        ['347 MB of 32 GB', 'Manage downloads'],
        ['352 MB of 32 GB', 'Manage downloads'],
        ['Manage downloads'],
        [noDownloadsMessage],
      ],
    );
  });
}

void _qualityTests() {
  testWidgets('the scripted run "downloads_quality" picks another default, and '
      'then a quality for one album, which it queues', (tester) async {
    expect(
      await _shotsOf(
        tester,
        'downloads_quality',
        () => [
          for (final text in const [
            '192 kbps · new downloads only',
            '320 kbps · new downloads only',
            'For downloads on this device.',
            'IN USE',
            'For this download only.',
            'DEFAULT',
            'Downloads queued.',
          ])
            if (find.text(text).hitTestable().evaluate().isNotEmpty) text,
        ],
      ),
      const [
        ['192 kbps · new downloads only'],
        ['For downloads on this device.', 'IN USE'],
        ['192 kbps · new downloads only'],
        ['320 kbps · new downloads only'],
        ['For this download only.', 'DEFAULT'],
        ['320 kbps · new downloads only', 'Downloads queued.'],
      ],
    );
  });
}
