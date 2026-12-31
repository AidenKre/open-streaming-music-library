import 'package:frontend/features/stats/viewmodel/period_state.dart';
import 'package:frontend/features/stats/viewmodel/stats_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/models/ui/library_row.dart';

/// Shown in place of a ranking of a period without listens.
const noListensInPeriodMessage = 'No listens in this period.';

/// Shown after the rows when the ones after them could not be read.
const rankingRowsFailedMessage = "Couldn't load more of this list.";

/// Shown after the last row when a new ranking could not be read.
const rankingUpdateFailedMessage = "Couldn't update this list.";

/// The ranking of the tracks, artists or albums of one period.
final class RankingState extends ValueEqual implements PeriodState {
  RankingState({
    required this.title,
    required this.summary,
    required this.status,
    required this.syncLine,
    required this.frame,
    required this.period,
    required this.picker,
    required List<RankingRow> rows,
    required this.moreStatus,
    required this.canPlay,
    required this.playOffReason,
    required this.isBusy,
    required this.isOffline,
  }) : rows = List.unmodifiable(rows);

  /// 'Top tracks'.
  final String title;

  /// How many rows the whole ranking has: '84 tracks played in November 2026'.
  /// Null while that is not known.
  final String? summary;

  /// Ready once rows are there, and it stays so while they are read again.
  final LoadStatus status;

  @override
  final SyncLine syncLine;

  @override
  final StatsFrame frame;

  /// Null for all time.
  @override
  final StatsPeriod? period;

  /// Null while it is closed.
  @override
  final StatsPicker? picker;

  /// Those read so far, in the order of the ranking.
  final List<RankingRow> rows;

  /// What is known of the rows after the last one.
  final LoadStatus moreStatus;

  /// Whether Play and Shuffle are on.
  final bool canPlay;

  /// Why they are off, where that is worth saying.
  final String? playOffReason;

  /// Whether something is being started.
  final bool isBusy;

  final bool isOffline;

  @override
  String? get note => null;

  @override
  String? get since => null;

  bool get canRefresh => !isOffline;

  @override
  List<Object?> get fields => [
    title,
    summary,
    status,
    syncLine,
    frame,
    period,
    picker,
    rows,
    moreStatus,
    canPlay,
    playOffReason,
    isBusy,
    isOffline,
  ];
}

final class RankingRow extends ValueEqual {
  const RankingRow(
    this.item, {
    required this.rank,
    required this.plays,
    required this.share,
    required this.isGone,
  });

  /// The track, artist or album as the library has it now, or had it last.
  final LibraryRow item;

  /// From 1.
  final int rank;

  /// '41 plays'; null without a full play.
  final String? plays;

  /// Its listening time as a part of that of the first row, from 0 to 1.
  final double share;

  /// Whether it has left the library. The row then has no tap, Play or menu.
  final bool isGone;

  String get id => item.id;

  bool get canPlay => !isGone && item.canPlay;

  @override
  List<Object?> get fields => [item, rank, plays, share, isGone];
}
