import 'package:frontend/features/stats/viewmodel/period_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/stats_period.dart';

const statsLoadFailedMessage = "Couldn't load your listening stats.";

/// Shown while nothing was ever listened to.
const noListensMessage = 'Play music to start building your listening history.';

/// Shown instead of [noListensMessage] while the server may know of listens:
/// before the first history sync of this device has ended.
const historyNotSyncedYetMessage = 'Your listening history has not synced yet.';

/// Shown at a row whose item has left the library.
const rowGoneMessage = 'No longer available';

final class StatsState extends ValueEqual implements PeriodState {
  const StatsState({
    required this.status,
    required this.syncLine,
    required this.note,
    required this.frame,
    required this.period,
    required this.numbers,
    required this.picker,
    required this.isOffline,
    required this.isBusy,
  });

  /// Ready once the [numbers] are there, and it stays so while they are taken
  /// again. An [EmptyStatus] says [noListensMessage], an [ErrorStatus] says
  /// [statsLoadFailedMessage] and can be retried.
  final LoadStatus status;

  @override
  final SyncLine syncLine;

  /// What the numbers may lack; null when nothing is known to be missing.
  @override
  final String? note;

  @override
  final StatsFrame frame;

  /// Null for all time, which has no other period.
  @override
  final StatsPeriod? period;

  /// Null until those of [period] have been read.
  final StatsNumbers? numbers;

  /// Null while it is closed.
  @override
  final StatsPicker? picker;

  final bool isOffline;

  /// Whether a track is being started.
  final bool isBusy;

  @override
  String? get since => numbers?.since;

  /// 'November 2026', 'All time'.
  String get title => period?.title ?? frame.label;

  bool get canRefresh => !isOffline;

  @override
  List<Object?> get fields => [
    status,
    syncLine,
    note,
    frame,
    period,
    numbers,
    picker,
    isOffline,
    isBusy,
  ];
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

/// All that the page shows of one snapshot of the listening history.
final class StatsNumbers extends ValueEqual {
  StatsNumbers({
    required this.since,
    required List<StatsTotal> totals,
    required this.chart,
    required List<StatsTopList> topLists,
  }) : totals = List.unmodifiable(totals),
       topLists = List.unmodifiable(topLists);

  /// 'Since 14 Mar 2024', the day of the first listen. Only for all time, and
  /// null without a listen.
  final String? since;

  final List<StatsTotal> totals;
  final StatsChart chart;

  /// Artists, albums, tracks.
  final List<StatsTopList> topLists;

  @override
  List<Object?> get fields => [since, totals, chart, topLists];
}

/// 'Unique tracks' and '1,204'.
final class StatsTotal extends ValueEqual {
  const StatsTotal(this.label, this.value);

  final String label;
  final String value;

  @override
  List<Object?> get fields => [label, value];
}

final class StatsChart extends ValueEqual {
  StatsChart({
    required this.title,
    required List<String> scale,
    required List<StatsBar> bars,
    required this.calendar,
  }) : scale = List.unmodifiable(scale),
       bars = List.unmodifiable(bars);

  /// 'Minutes per day'.
  final String title;

  /// The numbers at the start, the middle and the end of the scale. Empty when
  /// no bar has any listening.
  final List<String> scale;

  final List<StatsBar> bars;

  /// How the bars stand as the days of a calendar. Only for a month.
  final StatsCalendar? calendar;

  @override
  List<Object?> get fields => [title, scale, bars, calendar];
}

/// One hour, day, month or year of a chart.
final class StatsBar extends ValueEqual {
  const StatsBar({
    required this.label,
    String? spokenLabel,
    required this.number,
    required this.share,
    required this.isListed,
  }) : spokenLabel = spokenLabel ?? label;

  final String label;

  /// [label] in words that stand alone: the hours of a day say whether they are
  /// AM or PM.
  final String spokenLabel;

  /// Null for one that has not begun.
  final String? number;

  /// How much of the scale it fills, from 0 to 1; 0 without a listen.
  final double share;

  /// Whether a chart that has a row for each bar shows it. Such a chart of a
  /// day leaves out the hours without a listen, but never 12 AM and 12 PM.
  final bool isListed;

  @override
  List<Object?> get fields => [label, spokenLabel, number, share, isListed];
}

final class StatsCalendar extends ValueEqual {
  StatsCalendar({required List<String> weekdays, required this.daysBefore})
    : weekdays = List.unmodifiable(weekdays);

  /// 'Mon' and so on, from the first day of the week.
  final List<String> weekdays;

  /// How many places of the first row are empty.
  final int daysBefore;

  @override
  List<Object?> get fields => [weekdays, daysBefore];
}

/// The first items of [kind] by listening time.
final class StatsTopList extends ValueEqual {
  StatsTopList({
    required this.kind,
    required this.title,
    required List<StatsRow> rows,
  }) : rows = List.unmodifiable(rows);

  /// At most this many rows; See all has the others.
  static const length = 3;

  final ItemKind kind;

  /// 'Top artists'.
  final String title;

  final List<StatsRow> rows;

  @override
  List<Object?> get fields => [kind, title, rows];
}

final class StatsRow extends ValueEqual {
  const StatsRow({
    required this.id,
    required this.rank,
    required this.name,
    required this.time,
    required this.plays,
    required this.isGone,
    required this.canTap,
  });

  /// What the commands of a row take. No other row of its list has it. Never
  /// shown.
  final String id;

  /// From 1.
  final int rank;
  final String name;

  /// The listening time: '3 h 2 min'.
  final String time;

  /// '41 plays'; null without a full play.
  final String? plays;

  /// What the row says of the listening: the time, then the plays.
  String get detail => [time, ?plays].join(' · ');

  /// Whether the item has left the library. The row then says
  /// [rowGoneMessage] and has no item menu.
  final bool isGone;

  /// Off for an item that is gone and for a track that cannot play now.
  final bool canTap;

  @override
  List<Object?> get fields => [id, rank, name, time, plays, isGone, canTap];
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
