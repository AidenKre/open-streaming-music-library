// The local-calendar ranges. Every expected instant is written out as a UTC
// date and hour, independently of the model's arithmetic.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/listening_stats.dart';

import '../helpers/test_zones.dart';

/// The window's bounds as UTC instants.
(int?, int) _bounds(StatsWindow w) => (w.startUtcMs, w.endUtcMs);

/// Every bucket's length in hours, checking that they tile the window.
List<int> _hours(StatsWindow w, StatsBucketPlan plan) {
  expect(plan.spans.first.startUtcMs, w.startUtcMs);
  expect(plan.spans.last.endUtcMs, w.endUtcMs);
  for (var i = 1; i < plan.spans.length; i++) {
    expect(plan.spans[i].startUtcMs, plan.spans[i - 1].endUtcMs);
  }
  return [for (final s in plan.spans) (s.endUtcMs - s.startUtcMs) ~/ 3600000];
}

StatsWindow _pacific(StatsRange range) =>
    range.resolve(utcMs(2028, 12, 1), offsetAt: pacificZone);

void _dayTests() {
  group('local day', () {
    test('runs from local midnight to the next, with every hour bucket even '
        'ahead of now', () {
      final now = utcMs(2026, 6, 15, 2);
      final w = LocalDayRange(
        DateTime.utc(2026, 6, 15, 18, 45),
      ).resolve(now, offsetAt: fixedZone(const Duration(hours: 10)));
      expect(_bounds(w), (utcMs(2026, 6, 14, 14), utcMs(2026, 6, 15, 14)));
      expect(w.countedEndUtcMs, now);
      expect(w.unit, StatsBucketUnit.hour);
      expect(_hours(w, w.bucketPlan()), List.filled(24, 1));
    });

    test('the spring-forward day has 23 hours', () {
      final w = _pacific(LocalDayRange(DateTime.utc(2026, 3, 8)));
      expect(_bounds(w), (utcMs(2026, 3, 8, 8), utcMs(2026, 3, 9, 7)));
      expect(_hours(w, w.bucketPlan()), List.filled(23, 1));
    });

    test('the fall-back day has 25 hours', () {
      final w = _pacific(LocalDayRange(DateTime.utc(2026, 11, 1)));
      expect(_bounds(w), (utcMs(2026, 11, 1, 7), utcMs(2026, 11, 2, 8)));
      expect(_hours(w, w.bucketPlan()), List.filled(25, 1));
    });

    test('previous and next step one date, over a leap day, and equal dates '
        'give equal ranges', () {
      final first = LocalDayRange(DateTime.utc(2028, 3, 1));
      final leap = LocalDayRange(DateTime.utc(2028, 2, 29, 23, 59));
      expect(first.previous, leap);
      expect(first.previous.hashCode, leap.hashCode);
      expect(leap.next, first);
      expect(leap.next.firstDate, DateTime.utc(2028, 3, 1));
      expect(leap, isNot(first));
    });

    test('23:30 and 00:30 local are two dates in each of two zones', () {
      final east = fixedZone(const Duration(hours: 10));
      final west = fixedZone(const Duration(hours: -7));
      // East: 16 Jun 23:30 and 17 Jun 00:30, both on 16 Jun in UTC.
      expect(
        localDateOf(utcMs(2026, 6, 16, 13, 30), offsetAt: east),
        DateTime.utc(2026, 6, 16),
      );
      expect(
        localDateOf(utcMs(2026, 6, 16, 14, 30), offsetAt: east),
        DateTime.utc(2026, 6, 17),
      );
      // West: 23 Jun 23:30 and 24 Jun 00:30, both on 24 Jun in UTC.
      expect(
        localDateOf(utcMs(2026, 6, 24, 6, 30), offsetAt: west),
        DateTime.utc(2026, 6, 23),
      );
      expect(
        localDateOf(utcMs(2026, 6, 24, 7, 30), offsetAt: west),
        DateTime.utc(2026, 6, 24),
      );
    });
  });
}

void _weekStartTests() {
  group('local week start', () {
    test('a locale name gives its first day of the week', () {
      expect(firstWeekdayOfLocale('en_US'), DateTime.sunday);
      expect(firstWeekdayOfLocale('en-US'), DateTime.sunday);
      expect(firstWeekdayOfLocale('en_GB'), DateTime.monday);
      expect(firstWeekdayOfLocale('en-GB'), DateTime.monday);
      expect(firstWeekdayOfLocale('de_DE'), DateTime.monday);
      expect(firstWeekdayOfLocale('zz_ZZ'), DateTime.monday);
    });

    test('a Sunday-first and a Monday-first locale cut different weeks', () {
      LocalWeekRange week(int day, String locale) => LocalWeekRange(
        DateTime.utc(2026, 6, day),
        firstWeekday: firstWeekdayOfLocale(locale),
      );

      // 17 June 2026 is a Wednesday, 14 June a Sunday.
      expect(week(17, 'en_US').firstDate, DateTime.utc(2026, 6, 14));
      expect(week(17, 'en_GB').firstDate, DateTime.utc(2026, 6, 15));
      expect(week(14, 'en_US').firstDate, DateTime.utc(2026, 6, 14));
      expect(week(14, 'en_GB').firstDate, DateTime.utc(2026, 6, 8));
      expect(week(14, 'en_US'), week(20, 'en_US'));
      expect(week(14, 'en_US').hashCode, week(20, 'en_US').hashCode);
      expect(week(14, 'en_US'), isNot(week(21, 'en_US')));
      expect(week(17, 'en_US'), isNot(week(17, 'en_GB')));

      final window = week(
        17,
        'en_US',
      ).resolve(utcMs(2026, 7, 1), offsetAt: fixedZone(Duration.zero));
      expect(_bounds(window), (utcMs(2026, 6, 14), utcMs(2026, 6, 21)));
      expect(window.unit, StatsBucketUnit.day);
      expect(_hours(window, window.bucketPlan()), List.filled(7, 24));
    });
  });
}

void _weekStepTests() {
  group('local week previous and next', () {
    test('across a daylight-saving change', () {
      final week = LocalWeekRange(
        DateTime.utc(2026, 3, 8),
        firstWeekday: DateTime.monday,
      );
      final w = _pacific(week);
      expect(_bounds(w), (utcMs(2026, 3, 2, 8), utcMs(2026, 3, 9, 7)));
      expect(_hours(w, w.bucketPlan()), [24, 24, 24, 24, 24, 24, 23]);
      expect(_bounds(_pacific(week.previous)), (
        utcMs(2026, 2, 23, 8),
        utcMs(2026, 3, 2, 8),
      ));
      expect(_bounds(_pacific(week.next)), (
        utcMs(2026, 3, 9, 7),
        utcMs(2026, 3, 16, 7),
      ));
    });

    test('across a leap day', () {
      final week = LocalWeekRange(
        DateTime.utc(2028, 3, 8),
        firstWeekday: DateTime.monday,
      );
      expect(week.firstDate, DateTime.utc(2028, 3, 6));
      expect(week.previous.firstDate, DateTime.utc(2028, 2, 28));
      expect(week.previous.previous.firstDate, DateTime.utc(2028, 2, 21));
      expect(week.previous.next, week);
      expect(_bounds(_pacific(week.previous)), (
        utcMs(2028, 2, 28, 8),
        utcMs(2028, 3, 6, 8),
      ));
    });
  });
}

void _monthAndYearTests() {
  group('local month and year previous and next', () {
    test('months keep their own length over a leap day and a daylight-saving '
        'change', () {
      final february = LocalMonthRange(2028, 2);
      final feb = _pacific(february);
      expect(_bounds(feb), (utcMs(2028, 2, 1, 8), utcMs(2028, 3, 1, 8)));
      expect(feb.unit, StatsBucketUnit.day);
      expect(_hours(feb, feb.bucketPlan()), List.filled(29, 24));

      final march = _pacific(february.next);
      expect(february.next, LocalMonthRange(2028, 3));
      expect(_bounds(march), (utcMs(2028, 3, 1, 8), utcMs(2028, 4, 1, 7)));
      final days = _hours(march, march.bucketPlan());
      expect(days, hasLength(31));
      expect(days[11], 23);

      expect(february.previous, LocalMonthRange(2028, 1));
      expect(february.previous.previous, LocalMonthRange(2027, 12));
      expect(LocalMonthRange(2027, 12).next, LocalMonthRange(2028, 1));
      expect(
        LocalMonthRange(2027, 12).hashCode,
        february.previous.previous.hashCode,
      );
      expect(february, isNot(LocalMonthRange(2027, 2)));
      expect(february.previous.firstDate, DateTime.utc(2028, 1, 1));
    });

    test('a year is twelve local months, the leap February included', () {
      final year = LocalYearRange(2028);
      final w = _pacific(year);
      expect(_bounds(w), (utcMs(2028, 1, 1, 8), utcMs(2029, 1, 1, 8)));
      expect(w.unit, StatsBucketUnit.month);
      expect(_hours(w, w.bucketPlan()), [
        744, 696, 743, 720, 744, 720, 744, 744, 720, 744, 721, 744, //
      ]);
      expect(year.firstDate, DateTime.utc(2028, 1, 1));
      expect(year.previous, LocalYearRange(2027));
      expect(year.next, LocalYearRange(2029));
      expect(year.previous.next.hashCode, year.hashCode);
      expect(_bounds(_pacific(year.previous)), (
        utcMs(2027, 1, 1, 8),
        utcMs(2028, 1, 1, 8),
      ));
    });
  });
}

void _allTimeTests() {
  group('local all time', () {
    test('has no previous, and charts local years from the earliest listen '
        'to now', () {
      const range = LocalAllTimeRange();
      expect(range, isNot(isA<LocalPeriodRange>()));
      final now = utcMs(2028, 6, 1);
      final w = range.resolve(now, offsetAt: pacificZone);
      expect(_bounds(w), (null, now));
      expect(w.unit, StatsBucketUnit.year);

      // 1 January 2026 03:00 UTC is still 2025 on the Pacific coast.
      final plan = w.bucketPlan(earliestListenUtcMs: utcMs(2026, 1, 1, 3));
      expect(
        [for (final s in plan.spans) (s.startUtcMs, s.endUtcMs)],
        [
          for (final year in [2025, 2026, 2027, 2028])
            (utcMs(year, 1, 1, 8), utcMs(year + 1, 1, 1, 8)),
        ],
      );
      expect(plan.capped, isFalse);
      expect(w.bucketPlan().spans, isEmpty);
    });
  });
}

void _isLocalTests() {
  test('only the windows of the local ranges are local', () {
    final day = DateTime.utc(2026, 6, 15);
    for (final range in [
      LocalDayRange(day),
      LocalWeekRange(day, firstWeekday: DateTime.monday),
      LocalMonthRange(2026, 6),
      LocalYearRange(2026),
      const LocalAllTimeRange(),
    ]) {
      expect(_pacific(range).isLocal, isTrue, reason: '$range');
    }
    for (final range in [
      StatsRange.last7Days,
      StatsRange.thisUtcYear,
      const StatsRange.year(2026),
      StatsRange.allTime,
    ]) {
      expect(_pacific(range).isLocal, isFalse, reason: '$range');
    }
  });
}

void main() {
  _dayTests();
  _weekStartTests();
  _weekStepTests();
  _monthAndYearTests();
  _allTimeTests();
  _isLocalTests();
}
