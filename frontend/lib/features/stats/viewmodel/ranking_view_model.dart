import 'dart:async';
import 'dart:ui' show Rect;

import 'package:frontend/features/stats/viewmodel/build_ranking_state.dart';
import 'package:frontend/features/stats/viewmodel/period_choosing.dart';
import 'package:frontend/features/stats/viewmodel/ranking_commands.dart';
import 'package:frontend/features/stats/viewmodel/ranking_reading.dart';
import 'package:frontend/features/stats/viewmodel/ranking_state.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/keep_while_open.dart';
import 'package:frontend/models/app/page_arrivals.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/stats_period.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/listening_rank_pagers.dart';
import 'package:frontend/services/library_action_runner.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/library_refresh.dart';
import 'package:frontend/services/ranking_service.dart';
import 'package:frontend/services/snapshot_paging_controller.dart';
import 'package:riverpod/riverpod.dart';

/// The ranking that [destination] names, starting on its period. It lives as
/// long as the page is open on some tab.
class RankingViewModel extends ViewModel<RankingState>
    with PeriodChoosing<RankingState>
    implements RankingCommands {
  RankingViewModel(this.destination);

  final OpenRanking destination;

  late final _runner = LibraryActionRunner(
    () => ref,
    onBusy: (_) => ref.invalidateSelf(),
  );
  late final _refresh = LibraryRefresh(
    () => ref,
    withHistory: true,
    // A sync that did not end well leaves the ranking as it is.
    onEnd: (end) {
      if (end is NoSyncLine) _pages.renew();
    },
  );
  late final _service = ref.read(rankingServiceProvider);
  late final SnapshotPagingController<RankedEntry<Object>, Object> _pages =
      SnapshotPagingController(
        pageSize: rankingPageSize,
        capture: _capture,
        readPage: (token, after, limit) =>
            _service.page(destination.kind, token, after, limit),
        onExpired: () => _pages.renew(),
      )..addListener(_onPages);

  /// How many rows the whole ranking of each snapshot has.
  final _sizes = Expando<int>();
  late RankingReading _reading;
  bool _isOpened = false;

  @override
  DateTime get today => _reading.today;

  @override
  RankingState build() {
    keepWhileOpen(ref, destination);
    listenForArrivals(ref, destination, _pages.renew);
    if (!_isOpened) {
      _isOpened = true;
      final asked = destination.range;
      startOn(StatsFrame.of(asked), asked is LocalPeriodRange ? asked : null);
      _pages.renew();
    }
    _reading = ref.watch(
      rankingReadingProvider((
        kind: destination.kind,
        rows: _pages.rows,
        token: _pages.token,
        pickerRange: pickerPage?.range,
      )),
    );
    final token = _pages.token;
    return buildRankingState(
      _reading,
      (
        kind: destination.kind,
        frame: frame,
        period: period,
        pickerPage: pickerPage,
        firstWeekday: firstWeekday,
      ),
      (
        size: token == null ? null : _sizes[token],
        hasMore: _pages.hasMore,
        hasFailed: _pages.failed,
      ),
      isBusy: _runner.busy,
    );
  }

  Future<(HistorySnapshotToken, RankingRows?)> _capture(int limit) async {
    final (token, rows, size) = await _service.first(
      destination.kind,
      range,
      limit,
    );
    _sizes[token] = size;
    return (token, rows);
  }

  void _onPages() {
    if (ref.mounted) ref.invalidateSelf();
  }

  @override
  void onPeriodChanged() => _pages.refresh();

  @override
  void loadMore() => _pages.loadMore();

  @override
  void retry() => _pages.retry();

  @override
  void pressPlay() => _playAll((actions, list) => actions.playList(list));

  @override
  void pressShuffle() => _playAll((actions, list) => actions.shuffleList(list));

  void _playAll(
    Future<PlaybackOutcome> Function(
      LibraryActionControls actions,
      PlayableList list,
    )
    start,
  ) {
    final token = _pages.token;
    if (token == null || !state.canPlay) return;
    final list = RankingList(destination.kind, token);
    unawaited(
      _runner.run((actions) => start(actions, list)).then((outcome) {
        if (outcome is RejectedExpiredSnapshot && ref.mounted) _pages.renew();
      }),
    );
  }

  /// The row [id] with its item; null when there is none, or it has left the
  /// library.
  ({RankedItem item, RankingRow row})? _find(String id) {
    for (final (index, item) in (_reading.items ?? const []).indexed) {
      if (item.row.id != id) continue;
      return item.isGone ? null : (item: item, row: state.rows[index]);
    }
    return null;
  }

  @override
  void tapRow(String id) {
    switch (_find(id)?.item.item) {
      case ArtistItem(:final scope):
        _open(OpenArtist(scope));
      case AlbumItem(:final scope):
        _open(OpenAlbum(scope));
      case TrackItem():
        pressRowPlay(id);
      case null:
    }
  }

  @override
  void pressRowPlay(String id) {
    final found = _find(id);
    if (found == null || !found.row.canPlay) return;
    final item = found.item.item;
    unawaited(
      _runner.run(
        (actions) => switch (item) {
          TrackItem(:final track) => actions.playStatsTrack(track),
          ArtistItem() || AlbumItem() => actions.play(item.scope),
        },
      ),
    );
  }

  @override
  void longPressRow(String id, Rect anchor) => _openMenu(id, anchor);

  @override
  void rightClickRow(String id, Rect anchor) => _openMenu(id, anchor);

  void _openMenu(String id, Rect anchor) {
    final found = _find(id);
    if (found == null) return;
    _open(OpenItemMenu(LibraryItemSubject(found.item.item.scope), anchor));
  }

  void _open(Destination page) => ref.read(effectsCommandsProvider).open(page);

  @override
  Future<void> pressRefresh() async {
    if (state.canRefresh) await _refresh.press();
  }

  @override
  void pressSettings() => _open(const OpenSettings());
}

final rankingStateProvider = NotifierProvider.autoDispose
    .family<RankingViewModel, RankingState, OpenRanking>(RankingViewModel.new);

final rankingCommandsProvider = Provider.autoDispose
    .family<RankingCommands, OpenRanking>(
      (ref, destination) =>
          ref.watch(rankingStateProvider(destination).notifier),
    );
