// The numbers, the chart and the top lists of each frame.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/services/history/history_diagnostics.dart';

import 'stats_harness.dart';

void main() {
  _dayTests();
  _spokenTests();
  _clockChangeTests();
  _weekTests();
  _monthTests();
  _longFrameTests();
  _topListTests();
  _emptyTests();
}

void _dayTests() {
  test(
    'a day has the hours that hold a listen, and always 12 AM and 12 PM',
    () async {
      final h = await StatsHarness.create([
        listen(winter(2026, 12, 3, 7, 15), minutes: 12),
        listen(winter(2026, 12, 3, 7, 50), minutes: 1, track: 'a1'),
        listen(winter(2026, 12, 3, 9, 10), minutes: 24),
        // Under half a minute: time, but no play.
        listen(winter(2026, 12, 3, 9, 40), minutes: 0.4, track: 'k1'),
        listen(winter(2026, 12, 2, 23, 59), minutes: 50),
      ]);
      final state = await h.open(StatsFrame.day);

      expect(state.title, 'Thu 3 Dec 2026');
      expect(state.numbers!.totals, const [
        StatsTotal('Listening time', '0 h 37 m'),
        StatsTotal('Qualified plays', '3'),
        StatsTotal('Unique tracks', '2'),
        StatsTotal('Active hours', '2'),
      ]);
      final chart = state.numbers!.chart;
      expect(chart.title, 'Minutes per hour');
      expect(chart.scale, ['0', '15', '30']);
      expect(chart.calendar, isNull);
      expect(chart.bars, hasLength(24));
      expect(
        [
          for (final bar in chart.bars)
            if (bar.isListed) (bar.label, bar.number),
        ],
        [('12 AM', '0'), ('7:00', '13'), ('9:00', '24'), ('12 PM', null)],
      );
      // It is 10:30: that hour has begun and the next has not.
      expect(
        [for (final bar in chart.bars.getRange(9, 13)) bar.number],
        ['24', '0', null, null],
      );
      expect(chart.bars[7].share, closeTo(13 / 30, 1e-9));
      expect(chart.bars[8].share, 0);
    },
  );
}

void _spokenTests() {
  test(
    'a screen reader can tell a morning hour from the evening one, and hears '
    'the other times as they are written',
    () async {
      final h = await StatsHarness.create([
        listen(winter(2026, 12, 2, 7, 15), minutes: 12),
        listen(winter(2026, 12, 2, 19, 15), minutes: 9),
      ], now: winter(2026, 12, 2, 23, 30));
      final day = (await h.open(StatsFrame.day)).bars;
      expect((day[7].label, day[7].spokenLabel), ('7:00', '7:00 AM'));
      expect((day[19].label, day[19].spokenLabel), ('7:00', '7:00 PM'));

      for (final bar in (await h.open(StatsFrame.week)).bars) {
        expect(bar.spokenLabel, bar.label);
      }
    },
  );
}

void _clockChangeTests() {
  test('a day of 25 hours has the hour that comes twice as two bars', () async {
    final h = await StatsHarness.create([
      listen(summer(2026, 11, 1, 1, 30), minutes: 5),
      listen(winter(2026, 11, 1, 1, 30), minutes: 7),
    ], now: winter(2026, 11, 1, 23, 30));
    final state = await h.open(StatsFrame.day);

    expect(
      [
        for (final bar in state.bars)
          if (bar.isListed) (bar.label, bar.number),
      ],
      [('12 AM', '0'), ('1:00', '5'), ('1:00', '7'), ('12 PM', '0')],
    );
    expect(state.bars, hasLength(25));
    expect(state.bars.last.label, '11:00');
    expect(state.totals['Active hours'], '2');
  });
}

void _weekTests() {
  final listens = [
    listen(winter(2026, 11, 29, 23, 30), minutes: 50), // A Sunday.
    listen(winter(2026, 12, 2, 8), minutes: 20),
  ];
  for (final (locale, title, labels, numbers, days) in [
    (
      mondayFirst,
      '30 Nov - 6 Dec 2026',
      ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'],
      ['0', '0', '20', '0', null, null, null],
      '1',
    ),
    (
      sundayFirst,
      '29 Nov - 5 Dec 2026',
      ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'],
      ['50', '0', '0', '20', '0', null, null],
      '2',
    ),
  ]) {
    test('the week of $locale starts on ${labels.first}', () async {
      final h = await StatsHarness.create(listens, locale: locale);
      final state = await h.open(StatsFrame.week);

      expect(state.title, title);
      expect([for (final bar in state.bars) bar.label], labels);
      expect([for (final bar in state.bars) bar.number], numbers);
      expect(state.numbers!.chart.title, 'Minutes per day');
      expect(state.totals['Active days'], days);
    });
  }
}

void _monthTests() {
  for (final (locale, first, daysBefore) in [
    (mondayFirst, 'Mon', 1),
    (sundayFirst, 'Sun', 2),
  ]) {
    test('the month is a calendar from $first on, with its largest day '
        'deciding the unit', () async {
      final h = await StatsHarness.create([
        listen(winter(2026, 12, 1, 9), minutes: 30),
        listen(winter(2026, 12, 2, 9), minutes: 60),
        listen(winter(2026, 12, 2, 12), minutes: 90, track: 'a1'),
      ], locale: locale);
      final state = await h.open();

      final chart = state.numbers!.chart;
      expect(state.title, 'December 2026');
      expect(chart.title, 'Hours per day');
      expect(chart.scale, ['0', '1.5', '3.0']);
      expect(chart.bars, hasLength(31));
      expect(
        [for (final bar in chart.bars.take(4)) (bar.label, bar.number)],
        [('1', '0.5'), ('2', '2.5'), ('3', '0.0'), ('4', null)],
      );
      expect(chart.calendar!.weekdays.first, first);
      expect(chart.calendar!.weekdays, hasLength(7));
      expect(chart.calendar!.daysBefore, daysBefore);
    });
  }
}

void _longFrameTests() {
  final listens = [
    // Already 2025 in UTC.
    listen(winter(2024, 12, 31, 18), minutes: 60),
    listen(winter(2026, 1, 5), minutes: 45),
    listen(winter(2026, 2, 5), minutes: 75),
  ];

  test('a year has its months', () async {
    final h = await StatsHarness.create(listens);
    final state = await h.open(StatsFrame.year);

    expect(state.title, '2026');
    expect(state.numbers!.chart.title, 'Minutes per month');
    expect(
      [for (final bar in state.bars) (bar.label, bar.number)],
      [
        ('Jan', '45'),
        ('Feb', '75'),
        for (final month in [
          ...['Mar', 'Apr', 'May', 'Jun', 'Jul'],
          ...['Aug', 'Sep', 'Oct', 'Nov', 'Dec'],
        ])
          (month, '0'),
      ],
    );
    expect(state.numbers!.since, isNull);
  });

  test('all time has the years since the first listen, says its day and has '
      'no other period', () async {
    final h = await StatsHarness.create(listens);
    final state = await h.open(StatsFrame.allTime);

    expect(state.title, 'All time');
    expect(state.numbers!.since, 'Since 31 Dec 2024');
    expect(
      [for (final bar in state.bars) (bar.label, bar.number)],
      [('2024', '1.0'), ('2025', '0.0'), ('2026', '2.0')],
    );
    expect(state.totals['Active days'], '3');
    expect(state.period, isNull);
    h.commands
      ..pressPrevious()
      ..pressNext()
      ..pressCurrentPeriod()
      ..pressPeriod();
    expect(h.state, state);
    expect(h.stats.asked, hasLength(2));
  });
}

void _topListTests() {
  test('the lists have the first three by listening time, whatever their '
      'plays', () async {
    final h = await StatsHarness.create([
      listen(winter(2026, 12, 1, 1), minutes: 9, track: 'k1'),
      for (var minute = 0; minute < 4; minute++)
        listen(winter(2026, 12, 1, 2, minute), minutes: 2),
      for (var minute = 0; minute < 3; minute++)
        listen(winter(2026, 12, 1, 3, minute), minutes: 1, track: 'a1'),
      for (var minute = 0; minute < 5; minute++)
        listen(winter(2026, 12, 1, 4, minute), minutes: 0.55, track: 'z1'),
    ]);
    final state = await h.open();

    expect(
      [
        for (final list in state.numbers!.topLists)
          (
            list.kind,
            list.title,
            [for (final row in list.rows) row.name].join(' '),
          ),
      ],
      [
        (ItemKind.artist, 'Top artists', 'Di Ann Cy'),
        (ItemKind.album, 'Top albums', 'Kelp Moth Air'),
        (ItemKind.track, 'Top tracks', 'Haze Ember Fog'),
      ],
    );
    expect(
      [
        for (final row in state.topList(ItemKind.album).rows)
          (row.rank, row.plays),
      ],
      [(1, '1 play'), (2, '4 plays'), (3, '3 plays')],
    );
  });
}

void _emptyTests() {
  test('a period without a listen has zeros and no scale, and the page says '
      'so only when nothing was ever listened to', () async {
    final h = await StatsHarness.create([]);
    await h.historySynced();
    final none = await h.open();
    expect(none.status, _nothingHeard);

    await h.hear(listen(winter(2026, 11, 30)));
    h.commands.setFrame(StatsFrame.day);
    final state = await h.showsNumbers();
    expect(state.status, const ReadyStatus());
    expect(state.numbers!.chart.title, 'Minutes per hour');
    expect(state.numbers!.chart.scale, isEmpty);
    expect(state.bars.first.number, '0');
    expect(state.totals.values, ['0 h 0 m', '0', '0', '0']);
    expect(state.topList(ItemKind.track).rows, isEmpty);

    h.commands.setFrame(StatsFrame.allTime);
    expect((await h.showsNumbers()).numbers!.since, 'Since 30 Nov 2026');
  });

  test('before the first history sync the page does not say that nothing was '
      'listened to, and shows the listens that came with it', () async {
    final h = await StatsHarness.create([]);
    expect(
      (await h.open()).status,
      const EmptyStatus(message: historyNotSyncedYetMessage),
    );
    await h.hear(listen(winter(2026, 12, 2)));
    await h.historySynced();
    await h.shows((state) => state.listeningTime == '0 h 10 m');
    expect(h.state.status, const ReadyStatus());

    final asked = h.stats.asked.length;
    await h.historySynced();
    await h.container.pump();
    expect(h.stats.asked, hasLength(asked), reason: 'numbers stay as taken');
  });

  test('a server that syncs no history has none to wait for', () async {
    final h = await StatsHarness.create([]);
    await h.open();
    h.diagnostics = const HistoryDiagnostics(waitingForServerSupport: true);
    await h.shows((state) => state.status == _nothingHeard);
  });
}

const _nothingHeard = EmptyStatus(message: noListensMessage);
