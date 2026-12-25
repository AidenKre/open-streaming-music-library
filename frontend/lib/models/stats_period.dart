// The periods the statistics can show, and their names.

import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/models/listening_stats.dart';

/// How long a period of the statistics is.
enum StatsFrame {
  day('Day', currentLabel: 'Today'),
  week('Week', currentLabel: 'This week'),
  month('Month', currentLabel: 'This month'),
  year('Year', currentLabel: 'This year'),
  allTime('All time', currentLabel: null);

  const StatsFrame(this.label, {required this.currentLabel});

  final String label;

  /// The name of the period that holds today. Null for all time, which is the
  /// only one.
  final String? currentLabel;

  /// The period that holds [date], with weeks that start on [firstWeekday] (a
  /// [DateTime.weekday]). Null for all time.
  LocalPeriodRange? periodOf(DateTime date, {required int firstWeekday}) =>
      throw UnimplementedError();
}

extension StatsPeriodText on LocalPeriodRange {
  DateTime get lastDate => throw UnimplementedError();

  /// 'Tue 1 Dec 2026', '23 - 29 Nov 2026', 'November 2026', '2026'.
  String get title => throw UnimplementedError();

  /// 'Tue 1 Dec', '23-29 Nov', 'Nov 2026', '2026'.
  String get shortTitle => throw UnimplementedError();
}

/// The label of an hour on the axis of a day: '12 AM', '7:00', '12 PM', '1:00'.
String hourOnAxis(int utcMs, {required ZoneOffsetAt offsetAt}) =>
    throw UnimplementedError();
