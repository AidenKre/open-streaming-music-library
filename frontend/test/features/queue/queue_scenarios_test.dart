import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/track_row.dart';

import '../../helpers/app_fonts.dart';
import '../../scenarios/scenario_harness.dart';

void main() {
  setUpAll(loadAppFonts);

  _runTests();
}

/// The places and titles of the rows on screen, and the line of the head.
String _shown(WidgetTester tester) => [
  ...tester
      .widgetList<Text>(find.textContaining(RegExp('^[0-9]+ tracks')))
      .map((text) => text.data),
  for (final row in tester.widgetList<TrackRow>(find.byType(TrackRow)))
    if (row.number case final number?) '$number ${row.title}',
  if (find.textContaining('Nothing queued.').evaluate().isNotEmpty) 'nothing',
  if (find.text('4 added tracks cleared.').evaluate().isNotEmpty) 'a toast',
].join(', ');

void _runTests() {
  testWidgets('the run queue_tab takes one track out, clears those that were '
      'added and puts them back', (tester) async {
    expect(await shotsOfRun(tester, 'queue_tab', () => _shown(tester)), [
      '7 tracks  ·  28 min, 1 Glass Harbour, 2 Static Bloom, 3 Tidewater, '
          '4 Quiet Machines, 5 Amber Lines, 6 Second Sky, 7 Soft Moon',
      '6 tracks  ·  24 min, 1 Glass Harbour, 2 Static Bloom, 3 Quiet Machines, '
          '4 Amber Lines, 5 Second Sky, 6 Soft Moon',
      '2 tracks  ·  8 min, 1 Second Sky, 2 Soft Moon, a toast',
      '6 tracks  ·  24 min, 1 Glass Harbour, 2 Static Bloom, 3 Quiet Machines, '
          '4 Amber Lines, 5 Second Sky, 6 Soft Moon, a toast',
    ]);
  });

  testWidgets('the run queue_empty shows the queue with nothing in it', (
    tester,
  ) async {
    expect(await shotsOfRun(tester, 'queue_empty', () => _shown(tester)), [
      'nothing',
    ]);
  });
}
