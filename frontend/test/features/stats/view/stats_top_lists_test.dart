// The top lists and the month calendar as the page draws them.
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/stats/stats_viewmodel.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../fake_stats_commands.dart';
import 'stats_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _listTests();
  _rowTests();
  _calendarTests();
}

StatsState _withLists(List<StatsRow> tracks) => statsState(
  numbers: numbersOf(
    threeDays,
    topLists: topListsOf(
      artists: [statsRow(1, 'Ann'), statsRow(2, 'Bo'), statsRow(3, 'Cy')],
      albums: [statsRow(1, 'Moth')],
      tracks: tracks,
    ),
  ),
);

Future<FakeStatsCommands> _show(WidgetTester tester, List<StatsRow> tracks) =>
    showStats(tester, _withLists(tracks), window: wideWindow);

void _listTests() {
  testWidgets(
    'the three lists stand with their rows, each before its See all',
    (tester) async {
      final commands = await _show(tester, [statsRow(1, 'Ember')]);

      final [artists] = linesReading(tester, 'TOP ARTISTS');
      final [albums] = linesReading(tester, 'TOP ALBUMS');
      final [tracks] = linesReading(tester, 'TOP TRACKS');
      expect(artists.left, lessThan(albums.left));
      expect(albums.left, lessThan(tracks.left));
      final rows = [
        for (final name in ['1  Ann', '2  Bo', '3  Cy'])
          linesReading(tester, name).single.top,
      ];
      expect(rows, orderedEquals([...rows]..sort()));
      expect(rows.first, greaterThan(artists.top));

      for (final list in ['top artists', 'top albums', 'top tracks']) {
        await pressOnPage(tester, 'button See all $list');
      }
      expect(commands.calls, [
        'see all artist',
        'see all album',
        'see all track',
      ]);
    },
  );
}

void _rowTests() {
  testWidgets(
    'a row is tapped, and has its menu by long press and right-click',
    (tester) async {
      final commands = await _show(tester, [statsRow(1, 'Ember')]);
      final [row] = targetsNamed(tester, 'button 1, Ember, 1 h · 3 plays');

      await tester.tapAt(row.center);
      await tester.longPressAt(row.center);
      await tester.tapAt(row.center, buttons: kSecondaryButton);
      await tester.pump();

      expect(commands.calls, [
        'tap track Ember',
        'long press track Ember',
        'right click track Ember',
      ]);
      expect(commands.anchors, [
        row.center & Size.zero,
        row.center & Size.zero,
      ]);
    },
  );

  testWidgets('a track that cannot play keeps its menu, and a row that is gone '
      'says so and has none', (tester) async {
    final commands = await _show(tester, [
      statsRow(1, 'Ember', canTap: false),
      statsRow(2, 'Glow', plays: null, isGone: true, canTap: false),
    ]);
    expect(linesReading(tester, rowGoneMessage), hasLength(1));
    expect(linesReading(tester, '1 h'), hasLength(1));

    for (final name in ['1  Ember', '2  Glow']) {
      final at = linesReading(tester, name).single.center;
      await tester.tapAt(at);
      await tester.longPressAt(at);
      await tester.tapAt(at, buttons: kSecondaryButton);
    }
    await tester.pump();

    expect(commands.calls, [
      'long press track Ember',
      'right click track Ember',
    ]);
    expect(spokenLabels(tester), contains('2, Glow, 1 h'));
  });
}

void _calendarTests() {
  testWidgets(
    'the days of a month stand under their weekdays, and one that has '
    'not begun has no number',
    (tester) async {
      await showStats(
        tester,
        statsState(
          frame: .month,
          numbers: numbersOf(
            StatsChart(
              title: 'Minutes per day',
              scale: const ['0', '50', '100'],
              bars: [
                statsBar('10', '41', 0.41),
                statsBar('11', '77', 0.77),
                statsBar('12', null, 0),
              ],
              calendar: StatsCalendar(
                weekdays: const [
                  'Mon',
                  'Tue',
                  'Wed',
                  'Thu',
                  'Fri',
                  'Sat',
                  'Sun',
                ],
                daysBefore: 6,
              ),
            ),
          ),
        ),
      );

      Rect line(String text) => linesReading(tester, text).single;
      expect(line('41').center.dx, closeTo(line('Sun').center.dx, 0.1));
      expect(line('77').center.dx, closeTo(line('Mon').center.dx, 0.1));
      expect(line('77').top, greaterThan(line('41').bottom));
      expect(line('12').center.dy, closeTo(line('11').center.dy, 0.1));
      expect(spokenLabels(tester), containsAll(['10', '11', '12']));
    },
  );
}
