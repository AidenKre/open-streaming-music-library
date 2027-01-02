import 'package:frontend/features/stats/viewmodel/period_state.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:intl/intl.dart';

const _yearsOnPage = 6;

/// Six weeks: every month fits, and all pages are equally high.
const _daysOnPage = 42;

/// A page of the period picker, from which one period can be picked.
sealed class StatsPickerPage extends ValueEqual {
  const StatsPickerPage(this.firstDate);

  /// The page of the picker of [frame] that holds [period]. The last of the
  /// years up to [today] is that of today.
  static StatsPickerPage of(
    StatsFrame frame,
    LocalPeriodRange period, {
    required DateTime today,
  }) {
    final DateTime(:year, :month) = period.firstDate;
    return switch (frame) {
      StatsFrame.day || StatsFrame.week => _DaysPage(DateTime.utc(year, month)),
      StatsFrame.month => _MonthsPage(DateTime.utc(year)),
      StatsFrame.year => _YearsPage(
        DateTime.utc(
          today.year -
              _yearsOnPage * ((today.year - year) / _yearsOnPage).floor() -
              (_yearsOnPage - 1),
        ),
      ),
      StatsFrame.allTime => throw ArgumentError.value(frame, 'frame'),
    };
  }

  final DateTime firstDate;

  StatsPickerPage get previous;
  StatsPickerPage get next;

  /// The range whose chart has a bar for each cell.
  StatsRange get range;

  String get _title;
  List<DateTime> _dates(int firstWeekday);
  String _labelOf(DateTime date);
  bool _isOutside(DateTime date) => false;

  /// As it is drawn while [period] is on screen. [listenDates] are the first
  /// days of the cells known to have listens.
  StatsPicker draw({
    required LocalPeriodRange period,
    required DateTime today,
    required int firstWeekday,
    required Set<DateTime> listenDates,
  }) => StatsPicker(
    title: _title,
    weekdays: this is _DaysPage ? weekdaysFrom(firstWeekday) : const [],
    canGoNext: !next.firstDate.isAfter(today),
    cells: [
      for (final date in _dates(firstWeekday))
        StatsPickerCell(
          date: date,
          label: _labelOf(date),
          isChosen:
              !date.isBefore(period.firstDate) &&
              !date.isAfter(period.lastDate),
          isInFuture: date.isAfter(today),
          isOutside: _isOutside(date),
          hasListens: !_isOutside(date) && listenDates.contains(date),
        ),
    ],
  );

  @override
  List<Object?> get fields => [firstDate];
}

/// The days of a month, in whole weeks.
final class _DaysPage extends StatsPickerPage {
  const _DaysPage(super.firstDate);

  @override
  LocalMonthRange get range => LocalMonthRange(firstDate.year, firstDate.month);

  @override
  _DaysPage get previous => _DaysPage(range.previous.firstDate);

  @override
  _DaysPage get next => _DaysPage(range.next.firstDate);

  @override
  String get _title => range.title;

  @override
  List<DateTime> _dates(int firstWeekday) {
    final DateTime(:year, :month, :day) = LocalWeekRange(
      firstDate,
      firstWeekday: firstWeekday,
    ).firstDate;
    return [
      for (var i = 0; i < _daysOnPage; i++) DateTime.utc(year, month, day + i),
    ];
  }

  @override
  String _labelOf(DateTime date) => '${date.day}';

  @override
  bool _isOutside(DateTime date) => date.month != firstDate.month;
}

final class _MonthsPage extends StatsPickerPage {
  const _MonthsPage(super.firstDate);

  @override
  LocalYearRange get range => LocalYearRange(firstDate.year);

  @override
  _MonthsPage get previous => _MonthsPage(range.previous.firstDate);

  @override
  _MonthsPage get next => _MonthsPage(range.next.firstDate);

  @override
  String get _title => range.title;

  @override
  List<DateTime> _dates(int firstWeekday) => [
    for (var month = 1; month <= DateTime.monthsPerYear; month++)
      DateTime.utc(firstDate.year, month),
  ];

  @override
  String _labelOf(DateTime date) => DateFormat('MMM').format(date);
}

final class _YearsPage extends StatsPickerPage {
  const _YearsPage(super.firstDate);

  @override
  StatsRange get range => const LocalAllTimeRange();

  @override
  _YearsPage get previous =>
      _YearsPage(DateTime.utc(firstDate.year - _yearsOnPage));

  @override
  _YearsPage get next =>
      _YearsPage(DateTime.utc(firstDate.year + _yearsOnPage));

  @override
  String get _title =>
      '${firstDate.year} - ${firstDate.year + _yearsOnPage - 1}';

  @override
  List<DateTime> _dates(int firstWeekday) => [
    for (var i = 0; i < _yearsOnPage; i++) DateTime.utc(firstDate.year + i),
  ];

  @override
  String _labelOf(DateTime date) => '${date.year}';
}
