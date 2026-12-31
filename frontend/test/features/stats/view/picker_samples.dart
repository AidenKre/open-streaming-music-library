import 'package:frontend/features/stats/stats_viewmodel.dart';
import 'package:intl/intl.dart';

/// The day the approved pages are seen on.
final _today = DateTime.utc(2026, 12, 3);

/// The six weeks from [first] on, a Monday, as the page of [month]. Every fifth
/// day or so of the month that has begun has no listen.
StatsPicker daysPage(
  String title,
  DateTime first, {
  required int month,
  required bool Function(DateTime date) isChosen,
  bool canGoNext = true,
}) => StatsPicker(
  title: title,
  weekdays: const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'],
  canGoNext: canGoNext,
  cells: [
    for (var i = 0; i < 42; i++)
      _cell(
        DateTime.utc(first.year, first.month, first.day + i),
        label: DateFormat('d').format,
        isChosen: isChosen,
        isOutside: (date) => date.month != month,
        hasListens: (date) => (date.day * 7 + date.month) % 5 != 0,
      ),
  ],
);

StatsPickerCell _cell(
  DateTime date, {
  required String Function(DateTime date) label,
  required bool Function(DateTime date) isChosen,
  required bool Function(DateTime date) isOutside,
  required bool Function(DateTime date) hasListens,
}) => StatsPickerCell(
  date: date,
  label: label(date),
  isChosen: isChosen(date),
  isInFuture: date.isAfter(_today),
  isOutside: isOutside(date),
  hasListens: !isOutside(date) && !date.isAfter(_today) && hasListens(date),
);

/// The week of 23 November 2026.
final weekPicker = daysPage(
  'November 2026',
  DateTime.utc(2026, 10, 26),
  month: 11,
  isChosen: (date) =>
      date.isAfter(DateTime.utc(2026, 11, 22)) &&
      date.isBefore(DateTime.utc(2026, 11, 30)),
);

/// Tuesday 1 December 2026.
final dayPicker = daysPage(
  'December 2026',
  DateTime.utc(2026, 11, 30),
  month: 12,
  isChosen: (date) => date == DateTime.utc(2026, 12),
);

/// November 2026.
final monthPicker = StatsPicker(
  title: '2026',
  weekdays: const [],
  canGoNext: true,
  cells: [
    for (var month = 1; month <= 12; month++)
      _cell(
        DateTime.utc(2026, month),
        label: DateFormat('MMM').format,
        isChosen: (date) => date.month == 11,
        isOutside: (_) => false,
        hasListens: (_) => true,
      ),
  ],
);

/// 2025, of which and after are listens.
final yearPicker = StatsPicker(
  title: '2021 - 2026',
  weekdays: const [],
  canGoNext: true,
  cells: [
    for (var year = 2021; year <= 2026; year++)
      _cell(
        DateTime.utc(year),
        label: DateFormat('y').format,
        isChosen: (date) => date.year == 2025,
        isOutside: (_) => false,
        hasListens: (date) => date.year >= 2024,
      ),
  ],
);
