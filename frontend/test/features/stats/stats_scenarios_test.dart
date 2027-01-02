import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/stats/stats.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:frontend/features/stats/view/stats_picker.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/scenarios/all_scenarios.dart';
import 'package:frontend/scenarios/log_lines.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';
import '../../ui/design/print_piece.dart' show linesOf;
import 'view/stats_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _runTests();
  _pickerTests();
  _rankingTests();
}

/// Which of [texts] are on the [page] at each shot of the scenario [name].
Future<List<List<String>>> _shots(
  WidgetTester tester,
  String name,
  List<String> texts, {
  Finder? page,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = compactWindow;
  addTearDown(tester.view.reset);
  final shots = <List<String>>[];
  final probe = ScenarioProbe(tester);
  probe.onLine = (line) {
    if (!line.startsWith('SCENARIO_SHOT ')) return;
    final picker = find.byType(StatsPickerSheet);
    final words = [
      if (page == null)
        ...wordsOnPage(tester)
      else
        for (final line in linesOf(tester, page)) line.text,
      if (picker.evaluate().isNotEmpty)
        for (final line in linesOf(tester, picker)) line.text,
    ].join(' ');
    shots.add([
      for (final text in texts)
        if (words.contains(text)) text,
    ]);
  };
  probe.run([name], allScenarios());
  await probe.pumpToEnd();
  expect(probe.lines.last, scenarioDoneLine);
  return shots;
}

void _runTests() {
  testWidgets('the scripted run goes through the periods of every frame', (
    tester,
  ) async {
    expect(
      await _shots(tester, 'stats_periods', const [
        'December 2026',
        'Thu 3 Dec 2026',
        'Tue 1 Dec 2026',
        '2025',
        'Since 14 Mar 2024',
        // The listening time of each.
        '0 h 36 m',
        '2 h 3 m',
        '6 h 23 m',
        '13 d 22 h',
        '32 d 2 h',
      ]),
      const [
        ['December 2026'],
        ['Thu 3 Dec 2026', '0 h 36 m'],
        ['Tue 1 Dec 2026', '2 h 3 m'],
        ['6 h 23 m'],
        ['2025', '13 d 22 h'],
        // A bar of the chart is that of 2025.
        ['2025', 'Since 14 Mar 2024', '32 d 2 h'],
      ],
    );
  });

  for (final (name, texts, shown) in const [
    (
      'stats_none',
      [noListensMessage, 'UNIQUE TRACKS'],
      [
        [noListensMessage],
      ],
    ),
    (
      'stats_failed',
      ['TRY AGAIN', 'UNIQUE TRACKS'],
      [
        ['TRY AGAIN'],
        ['UNIQUE TRACKS'],
      ],
    ),
    (
      'stats_sync',
      [SyncingLine.sentence, SyncFailedLine.sentence, 'UNIQUE TRACKS'],
      [
        ['UNIQUE TRACKS'],
        // A sync that runs shows on the refresh button alone.
        ['UNIQUE TRACKS'],
        [SyncFailedLine.sentence, 'UNIQUE TRACKS'],
        ['UNIQUE TRACKS'],
      ],
    ),
    (
      'stats_offline',
      ['2 listens from this device are not uploaded yet.', 'UNIQUE TRACKS'],
      [
        ['2 listens from this device are not uploaded yet.', 'UNIQUE TRACKS'],
      ],
    ),
  ]) {
    testWidgets('the scripted run "$name" shows its state at each step', (
      tester,
    ) async {
      expect(await _shots(tester, name, texts), shown);
    });
  }
}

void _pickerTests() {
  testWidgets('the scripted run "stats_picker" turns the picker, picks from it '
      'and closes it', (tester) async {
    expect(
      await _shots(tester, 'stats_picker', const [
        'Jan Feb',
        // The weekdays of the picker, and the day its first week begins with.
        'Sat 31 1',
        '2021 - 2026',
      ]),
      const [
        <String>[],
        ['Jan Feb'],
        ['Jan Feb'],
        <String>[],
        <String>[],
        ['Sat 31 1'],
        <String>[],
        ['2021 - 2026'],
        <String>[],
      ],
    );
  });
}

void _rankingTests() {
  for (final (name, texts, shown) in const [
    (
      'ranking_tracks',
      ['84 tracks played in November 2026', 'October 2026', 'All time'],
      [
        ['84 tracks played in November 2026'],
        ['84 tracks played in November 2026'],
        ['October 2026'],
        <String>[],
      ],
    ),
    (
      'ranking_artists',
      ['6 artists played', 'Mira Velde'],
      [
        ['6 artists played', 'Mira Velde'],
        ['6 artists played', 'Mira Velde'],
      ],
    ),
    (
      'ranking_albums',
      ['23 albums played', 'Salt and Signal'],
      [
        ['23 albums played', 'Salt and Signal'],
        ['23 albums played', 'Salt and Signal'],
      ],
    ),
    (
      'ranking_failed',
      ['TRY AGAIN', 'SHUFFLE'],
      [
        ['TRY AGAIN'],
        ['SHUFFLE'],
      ],
    ),
    (
      // The end of the list is out of sight.
      'ranking_more_failed',
      ['SHUFFLE'],
      [
        ['SHUFFLE'],
        ['SHUFFLE'],
        ['SHUFFLE'],
      ],
    ),
    (
      'ranking_none',
      [noListensInPeriodMessage, 'SHUFFLE'],
      [
        [noListensInPeriodMessage],
      ],
    ),
    (
      'ranking_offline',
      ['Nothing here plays offline.'],
      [
        ['Nothing here plays offline.'],
      ],
    ),
  ]) {
    testWidgets('the scripted run "$name" shows its state at each step', (
      tester,
    ) async {
      expect(
        await _shots(tester, name, texts, page: find.byType(RankingPage)),
        shown,
      );
    });
  }
}
