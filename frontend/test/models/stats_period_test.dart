import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/stats_period.dart';

import '../helpers/test_zones.dart';

void main() {
  _frameTests();
  _nameTests();
  _hourTests();
}

void _frameTests() {
  test('each frame has the period that holds a day, and all time has none', () {
    final date = DateTime.utc(2026, 11, 29); // A Sunday.
    LocalPeriodRange? periodOf(StatsFrame frame, int firstWeekday) =>
        frame.periodOf(date, firstWeekday: firstWeekday);

    expect(
      [
        for (final frame in StatsFrame.values)
          periodOf(frame, DateTime.monday)?.firstDate,
      ],
      [
        DateTime.utc(2026, 11, 29),
        DateTime.utc(2026, 11, 23),
        DateTime.utc(2026, 11),
        DateTime.utc(2026),
        null,
      ],
    );
    expect(
      periodOf(StatsFrame.week, DateTime.sunday)?.firstDate,
      DateTime.utc(2026, 11, 29),
    );
  });
}

void _nameTests() {
  LocalWeekRange weekOf(int year, int month, int day) => LocalWeekRange(
    DateTime.utc(year, month, day),
    firstWeekday: DateTime.monday,
  );

  test('a period is named in full and in short', () {
    final periods = [
      LocalDayRange(DateTime.utc(2026, 12)),
      weekOf(2026, 11, 25),
      weekOf(2026, 12, 3),
      weekOf(2027, 1, 1),
      LocalMonthRange(2026, 11),
      LocalYearRange(2025),
    ];

    expect(
      [for (final period in periods) (period.title, period.shortTitle)],
      [
        ('Tue 1 Dec 2026', 'Tue 1 Dec'),
        ('23 - 29 Nov 2026', '23-29 Nov'),
        ('30 Nov - 6 Dec 2026', '30 Nov-6 Dec'),
        ('28 Dec 2026 - 3 Jan 2027', '28 Dec-3 Jan'),
        ('November 2026', 'Nov 2026'),
        ('2025', '2025'),
      ],
    );
    expect(
      [for (final period in periods) period.lastDate],
      [
        DateTime.utc(2026, 12),
        DateTime.utc(2026, 11, 29),
        DateTime.utc(2026, 12, 6),
        DateTime.utc(2027, 1, 3),
        DateTime.utc(2026, 11, 30),
        DateTime.utc(2025, 12, 31),
      ],
    );
  });
}

void _hourTests() {
  test('only midnight and noon say which half of the day it is', () {
    String at(int hour, [int minute = 0]) => hourOnAxis(
      utcMs(2026, 6, 15, hour, minute),
      offsetAt: fixedZone(Duration.zero),
    );

    expect(
      [at(0), at(1), at(11), at(12), at(13), at(23)],
      ['12 AM', '1:00', '11:00', '12 PM', '1:00', '11:00'],
    );
    // An hour after a change of half an hour.
    expect(at(12, 30), '12:30');
  });
}
