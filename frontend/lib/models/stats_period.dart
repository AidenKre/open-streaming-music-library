// The periods the statistics can show, and their names.

import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:intl/intl.dart';

/// How long a period of the statistics is.
enum StatsFrame {
  day('Day', currentLabel: 'Today'),
  week('Week', currentLabel: 'This week'),
  month('Month', currentLabel: 'This month'),
  year('Year', currentLabel: 'This year'),
  allTime('All time', currentLabel: null);

  const StatsFrame(this.label, {required this.currentLabel});

  /// The frame of a period of the device's own time. Throws an [ArgumentError]
  /// for any other range, which no page of a period shows.
  static StatsFrame of(StatsRange range) => switch (range) {
    LocalDayRange() => day,
    LocalWeekRange() => week,
    LocalMonthRange() => month,
    LocalYearRange() => year,
    LocalAllTimeRange() => allTime,
    RollingDaysRange() ||
    ThisUtcYearRange() ||
    UtcYearRange() ||
    AllTimeRange() => throw ArgumentError.value(range, 'range'),
  };

  final String label;

  /// The name of the period that holds today. Null for all time, which is the
  /// only one.
  final String? currentLabel;

  /// The period that holds [date], with weeks that start on [firstWeekday] (a
  /// [DateTime.weekday]). Null for all time.
  LocalPeriodRange? periodOf(DateTime date, {required int firstWeekday}) =>
      switch (this) {
        day => LocalDayRange(date),
        week => LocalWeekRange(date, firstWeekday: firstWeekday),
        month => LocalMonthRange(date.year, date.month),
        year => LocalYearRange(date.year),
        allTime => null,
      };
}

extension StatsPeriodText on LocalPeriodRange {
  DateTime get lastDate {
    final DateTime(:year, :month, :day) = next.firstDate;
    return DateTime.utc(year, month, day - 1);
  }

  /// 'Tue 1 Dec 2026', '23 - 29 Nov 2026', 'November 2026', '2026'.
  String get title => switch (this) {
    LocalDayRange() => _text('E d MMM y', firstDate),
    LocalWeekRange() =>
      '${_text(_weekStartPattern(withYear: true), firstDate)} - '
          '${_text('d MMM y', lastDate)}',
    LocalMonthRange() => _text('MMMM y', firstDate),
    LocalYearRange() => '${firstDate.year}',
  };

  /// 'Tue 1 Dec', '23-29 Nov', 'Nov 2026', '2026'.
  String get shortTitle => switch (this) {
    LocalDayRange() => _text('E d MMM', firstDate),
    LocalWeekRange() =>
      '${_text(_weekStartPattern(withYear: false), firstDate)}-'
          '${_text('d MMM', lastDate)}',
    LocalMonthRange() => _text('MMM y', firstDate),
    LocalYearRange() => '${firstDate.year}',
  };

  /// The first day of a week says only what differs from the last one.
  String _weekStartPattern({required bool withYear}) {
    if (withYear && firstDate.year != lastDate.year) return 'd MMM y';
    return firstDate.month == lastDate.month ? 'd' : 'd MMM';
  }
}

String _text(String pattern, DateTime date) => DateFormat(pattern).format(date);

/// The label of an hour on the axis of a day: '12 AM', '7:00', '12 PM', '1:00'.
String hourOnAxis(int utcMs, {required ZoneOffsetAt offsetAt}) {
  final wall = wallClockAt(utcMs, offsetAt);
  return wall.hour % 12 == 0 && wall.minute == 0
      ? DeviceTimeFormatter(offsetAt: offsetAt).hourLabel(utcMs)
      : _text('h:mm', wall);
}

/// 'Mon' and so on, from [firstWeekday] (a [DateTime.weekday]) on.
List<String> weekdaysFrom(int firstWeekday) => [
  for (var i = 0; i < DateTime.daysPerWeek; i++)
    // 1 January 2024 was a Monday.
    _text('E', DateTime.utc(2024, 1, firstWeekday + i)),
];
