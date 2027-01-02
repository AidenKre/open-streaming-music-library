import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/stats_period.dart';

/// What the sync line, the frames, the period buttons and the picker over a
/// page of a period show.
abstract interface class PeriodState {
  SyncLine get syncLine;

  /// What the page may lack; null when nothing is known to be missing.
  String? get note;

  StatsFrame get frame;

  /// Null for all time, which has no other period.
  StatsPeriod? get period;

  /// 'Since March 2024', shown for all time; null when not known.
  String? get since;

  /// Null while it is closed.
  StatsPicker? get picker;
}

final class StatsPeriod extends ValueEqual {
  const StatsPeriod({
    required this.title,
    required this.shortTitle,
    required this.canGoNext,
    required this.canGoToCurrent,
  });

  /// '23 - 29 Nov 2026'.
  final String title;

  /// '23-29 Nov', where there is little room.
  final String shortTitle;

  /// Off when the next period has not begun.
  final bool canGoNext;

  /// Off while the current period is shown.
  final bool canGoToCurrent;

  @override
  List<Object?> get fields => [title, shortTitle, canGoNext, canGoToCurrent];
}

/// One page of the picker: the days of a month, the months of a year, or some
/// years.
final class StatsPicker extends ValueEqual {
  StatsPicker({
    required this.title,
    required List<String> weekdays,
    required List<StatsPickerCell> cells,
    required this.canGoNext,
  }) : weekdays = List.unmodifiable(weekdays),
       cells = List.unmodifiable(cells);

  /// 'November 2026', '2026', '2021 - 2026'.
  final String title;

  /// What stands above the days, from the first day of the week. Empty for
  /// months and years.
  final List<String> weekdays;

  final List<StatsPickerCell> cells;

  /// Off when the next page has not begun.
  final bool canGoNext;

  @override
  List<Object?> get fields => [title, weekdays, cells, canGoNext];
}

final class StatsPickerCell extends ValueEqual {
  const StatsPickerCell({
    required this.date,
    required this.label,
    required this.isChosen,
    required this.isInFuture,
    required this.isOutside,
    required this.hasListens,
  });

  /// Its first day, for `StatsCommands.pickPeriod`.
  final DateTime date;

  final String label;

  /// Whether it is in the period on screen.
  final bool isChosen;

  /// It cannot be picked then.
  final bool isInFuture;

  /// Whether it is a day of the month before or after.
  final bool isOutside;

  /// Whether listens are known of it. Never told of one that [isOutside].
  final bool hasListens;

  @override
  List<Object?> get fields => [
    date,
    label,
    isChosen,
    isInFuture,
    isOutside,
    hasListens,
  ];
}
