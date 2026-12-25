import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';
import '../../ui/design/page_stage.dart' show compactWindow;

void main() {
  setUpAll(loadAppFonts);

  _runTests();
  _syncRunTests();
}

/// Those of a few texts that the screen shows, and how many switches are off.
String _shown() {
  Finder seen(String text) => find.textContaining(text).hitTestable();
  return [
    for (final text in const [
      'Notify about changes',
      'Rediscover',
      'No setting matches “echo”.',
      'Original (FLAC)',
    ])
      if (seen(text).evaluate().isNotEmpty) text,
    '${seen('Off').evaluate().length} off',
  ].join(', ');
}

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
        'Notify about changes, Rediscover, 2 off',
        'Notify about changes, Rediscover, 3 off',
        'Notify about changes, 1 off',
        'No setting matches “echo”., 0 off',
        'Notify about changes, Rediscover, 3 off',
        'Original (FLAC), 0 off',
      ]);
    },
  );
}

void _syncRunTests() {
  testWidgets('the scripted run of Sync & storage syncs badly and well, clears '
      'the covers and goes offline', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = compactWindow;
    addTearDown(tester.view.reset);
    const texts = [
      'Up to date',
      'Syncing your library…',
      "Couldn't sync your library.",
      '48 MB',
      '0 bytes',
      'until it is reset',
      'Unavailable while offline',
    ];
    final shown = <String>[];
    final probe = ScenarioProbe(tester);
    probe.onLine = (line) {
      if (!line.startsWith('SCENARIO_SHOT ')) return;
      shown.add(
        [
          for (final text in texts)
            if (find.textContaining(text).hitTestable().evaluate().isNotEmpty)
              text,
        ].join(', '),
      );
    };

    probe.run(['settings_sync'], allScenarios());
    await probe.pumpToEnd();

    expect(probe.lines.last, scenarioDoneLine);
    expect(shown, [
      'Up to date, 48 MB',
      'Up to date, Syncing your library…, 48 MB',
      "Up to date, Couldn't sync your library., 48 MB",
      'Up to date, 48 MB',
      'Up to date, 0 bytes',
      'Up to date, 0 bytes, until it is reset',
      'Up to date, 0 bytes, Unavailable while offline',
    ]);
  });
}
