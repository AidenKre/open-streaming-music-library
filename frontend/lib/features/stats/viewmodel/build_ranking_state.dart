import 'package:frontend/features/stats/viewmodel/period_choosing.dart';
import 'package:frontend/features/stats/viewmodel/period_state.dart';
import 'package:frontend/features/stats/viewmodel/ranking_reading.dart';
import 'package:frontend/features/stats/viewmodel/ranking_state.dart';
import 'package:frontend/features/stats/viewmodel/stats_picker_page.dart';
import 'package:frontend/features/stats/viewmodel/stats_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/stats_period.dart';

/// What the user chose to see.
typedef RankingChoice = ({
  ItemKind kind,
  StatsFrame frame,
  LocalPeriodRange? period,
  StatsPickerPage? pickerPage,
  int firstWeekday,
});

/// Where the paging stands. [size] is of the whole ranking, null while it is
/// not known.
typedef RankingPaging = ({int? size, bool hasMore, bool hasFailed});

/// The state of the page from what the model says ([reading]).
RankingState buildRankingState(
  RankingReading reading,
  RankingChoice choice,
  RankingPaging paging, {
  required bool isBusy,
}) {
  final (:kind, :frame, :period, :pickerPage, :firstWeekday) = choice;
  final items = reading.items;
  final shown = periodShown(
    frame,
    period,
    today: reading.today,
    firstWeekday: firstWeekday,
  );
  return RankingState(
    title: topTitleOf(kind),
    summary: _summaryOf(kind, frame, shown, paging.size),
    status: switch (items) {
      null when paging.hasFailed => const ErrorStatus(
        message: statsLoadFailedMessage,
        canRetry: true,
      ),
      null => const LoadingStatus(),
      [] => EmptyStatus(
        message: period == null ? noListensMessage : noListensInPeriodMessage,
      ),
      _ => const ReadyStatus(),
    },
    syncLine: reading.syncLine,
    frame: frame,
    period: shown,
    picker: period == null
        ? null
        : pickerPage?.draw(
            period: period,
            today: reading.today,
            firstWeekday: firstWeekday,
            listenDates: reading.listenDates,
          ),
    rows: _rowsOf(items ?? const []),
    moreStatus: _moreStatusOf(paging, hasRows: items != null),
    canPlay: reading.play.canPlay && (items?.isNotEmpty ?? false),
    playOffReason: (items?.isEmpty ?? true) ? null : reading.play.offReason,
    isBusy: isBusy,
    isOffline: reading.isOffline,
  );
}

/// '84 tracks played in November 2026', without the number while [size] is not
/// known.
String _summaryOf(
  ItemKind kind,
  StatsFrame frame,
  StatsPeriod? period,
  int? size,
) {
  final (one, many, unknown) = switch (kind) {
    ItemKind.track => ('1 track', 'tracks', 'Tracks'),
    ItemKind.artist => ('1 artist', 'artists', 'Artists'),
    ItemKind.album => ('1 album', 'albums', 'Albums'),
  };
  final count = size == null ? unknown : countText(size, one, many);
  if (period == null) return '$count played';
  final preposition = frame == StatsFrame.day ? 'on' : 'in';
  return '$count played $preposition ${period.title}';
}

List<RankingRow> _rowsOf(List<RankedItem> items) {
  final most = items.firstOrNull?.seconds ?? 0;
  return [
    for (final (index, (item: _, :row, :seconds, :plays, :isGone))
        in items.indexed)
      RankingRow(
        row,
        rank: index + 1,
        plays: playCountText(plays),
        share: most > 0 ? seconds / most : 0,
        isGone: isGone,
      ),
  ];
}

LoadStatus _moreStatusOf(RankingPaging paging, {required bool hasRows}) {
  if (!hasRows) return const ReadyStatus();
  if (paging.hasFailed) {
    return ErrorStatus(
      message: paging.hasMore
          ? rankingRowsFailedMessage
          : rankingUpdateFailedMessage,
      canRetry: true,
    );
  }
  return paging.hasMore ? const LoadingStatus() : const ReadyStatus();
}
