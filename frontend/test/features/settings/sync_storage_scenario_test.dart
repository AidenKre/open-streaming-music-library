import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';
import 'view/sync_storage_stage.dart' show wordsOn;

void main() {
  setUpAll(loadAppFonts);

  _runTests();
}

/// Those of a few texts that the page has.
String _shown(WidgetTester tester) {
  final words = wordsOn(tester);
  return [
    for (final text in const [
      '1 conflict needs your choice',
      '30.5 s played',
      'Last sync failed',
      'Up to date',
      'Waiting to upload',
      'Waiting to send',
      '18 more albums',
      'Downloads 0 tracks',
    ])
      if (words.contains(text)) text,
    if (find.textContaining('copy of the event').evaluate().isNotEmpty) 'asks',
  ].join(', ');
}

void _runTests() {
  testWidgets("the scripted run keeps the server's copy, tries the history "
      'again, looks at the uploads and deletes the downloads', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 2400);
    addTearDown(tester.view.reset);
    final shown = <String>[];
    final probe = ScenarioProbe(tester);
    probe.onLine = (line) {
      if (line.startsWith('SCENARIO_SHOT ')) shown.add(_shown(tester));
    };

    probe.run(['sync_storage'], allScenarios());
    await probe.pumpToEnd();

    expect(probe.lines.last, scenarioDoneLine);
    expect(find.byType(SyncStoragePage), findsOneWidget);
    expect(shown, [
      '1 conflict needs your choice, 18 more albums',
      '1 conflict needs your choice, 30.5 s played, Last sync failed, '
          'Waiting to upload, 18 more albums',
      '1 conflict needs your choice, 30.5 s played, Last sync failed, '
          'Waiting to upload, 18 more albums, asks',
      'Last sync failed, Waiting to upload, 18 more albums',
      'Up to date, Waiting to upload, 18 more albums',
      'Up to date, Waiting to send, 18 more albums',
      'Up to date, Waiting to send, Downloads 0 tracks',
    ]);
  });
}
