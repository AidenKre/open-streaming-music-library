import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/history_event.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/listening_rank_pagers.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/snapshot_paging_controller.dart';
import 'package:frontend/ui/listening_stats/stats_ranked_card.dart';

/// Which statistics ranking a "See all" page shows.
enum StatsRankingKind { tracks, artists, albums }

/// A "See all" ranking page's input and presentation state: keyset
/// pages of one snapshot.
abstract interface class ListeningRankingControls implements Listenable {
  StatsRankingKind get kind;

  /// The snapshot's range.
  StatsRange get range;

  /// The loaded cards of the current snapshot, in rank order; null until
  /// its first page arrives (or while it failed).
  List<StatsRankedCard>? get cards;

  /// Another page can be loaded.
  bool get hasMore;

  /// The last request failed; [retry] repeats it. Loaded cards stay.
  bool get failed;

  /// The snapshot changed under the ranking: paging stopped; [refresh].
  bool get expired;

  /// Which notice to show: [SnapshotStaleness.fresh] shows none.
  SnapshotStaleness get notice;

  /// Bumped for every new snapshot; the view resets its scroll position.
  int get snapshotEpoch;

  /// Loads the next page (no-op while one is in flight, failed or none is
  /// left).
  void loadMore();

  /// Repeats the failed request once.
  void retry();

  /// Captures a new snapshot of the same range and starts at page 1.
  void refresh();

  /// A track card tap: that single track, through `LibraryActions`.
  Future<PlaybackOutcome> playTrack(TrackUI track);

  void dispose();
}

typedef ListeningRankingFactory =
    ListeningRankingControls Function(
      StatsRankingKind kind,
      HistorySnapshotToken token,
    );

/// Creates a "See all" page's controller over [token] (page-scoped: the
/// page creates it on entry and disposes it on close). Override in tests.
final listeningRankingControllerFactoryProvider =
    Provider<ListeningRankingFactory>(
      (ref) =>
          (kind, token) => ListeningRankingController(ref, kind, token),
    );

/// One page of a ranking, whatever its kind.
typedef _PageResult = SnapshotPageResult<RankedEntry<Object>, Object>;

/// A ranking's two reads: a page of a snapshot, and a new snapshot of the
/// range with its first page (one transaction).
typedef _Fetchers = ({
  ReadSnapshotPage<RankedEntry<Object>, Object> page,
  CaptureSnapshot<RankedEntry<Object>, Object> first,
});

_PageResult _toPage<E extends Object, K extends Object>(
  SnapshotPageResult<RankedPageEntry<E, K>, RankCursor<K>> result,
) => switch (result) {
  SnapshotPage(:final items, :final nextCursor) => SnapshotPage(
    <RankedEntry<Object>>[for (final i in items) i.entry],
    nextCursor,
  ),
  SnapshotExpired() => const SnapshotExpired(),
};

_Fetchers _fetcher<E extends Object, K extends Object>(
  SnapshotPager<RankedPageEntry<E, K>, RankCursor<K>> pager,
  StatsRange range,
  Future<
    (
      HistorySnapshotToken,
      SnapshotPageResult<RankedPageEntry<E, K>, RankCursor<K>>,
    )
  >
  Function(StatsRange range, int limit)
  first,
) => (
  page: (token, after, limit) async =>
      _toPage(await pager.page(token, after as RankCursor<K>?, limit)),
  first: (limit) async {
    final (token, result) = await first(range, limit);
    return (token, _toPage(result));
  },
);

class ListeningRankingController extends ChangeNotifier
    implements ListeningRankingControls {
  ListeningRankingController(this._ref, this.kind, HistorySnapshotToken token)
    : range = token.filterKey as StatsRange,
      _fetchers = switch (kind) {
        StatsRankingKind.tracks => _fetcher(
          _ref.read(topTracksPagerProvider),
          token.filterKey as StatsRange,
          _ref.read(topTracksPagerProvider).first,
        ),
        StatsRankingKind.artists => _fetcher(
          _ref.read(topArtistsPagerProvider),
          token.filterKey as StatsRange,
          _ref.read(topArtistsPagerProvider).first,
        ),
        StatsRankingKind.albums => _fetcher(
          _ref.read(topAlbumsPagerProvider),
          token.filterKey as StatsRange,
          _ref.read(topAlbumsPagerProvider).first,
        ),
      } {
    _pages
      ..addListener(_onPages)
      ..startOn(token);
  }

  final Ref _ref;
  final _Fetchers _fetchers;

  @override
  final StatsRankingKind kind;

  @override
  final StatsRange range;

  late final _pages = SnapshotPagingController<RankedEntry<Object>, Object>(
    pageSize: rankingPageSize,
    capture: _fetchers.first,
    readPage: _fetchers.page,
    watchFreshness: (token) => _ref
        .read(snapshotFreshnessProvider)
        .watch(token, kinds: const {HistoryKind.play}),
  );

  StreamSubscription<CurrentStatsEntities>? _watch;

  /// The rows that [_cards] show and [_watch] follows.
  List<RankedEntry<Object>> _entries = const [];
  List<StatsRankedCard>? _cards;

  /// The last catalog read and how many leading entries it was read for;
  /// later entries are not yet known, so they stay available.
  CurrentStatsEntities? _current;
  int _known = 0;

  @override
  List<StatsRankedCard>? get cards => _cards;

  @override
  bool get hasMore => _pages.hasMore;

  @override
  bool get failed => _pages.failed;

  @override
  bool get expired => _pages.expired;

  @override
  SnapshotStaleness get notice => _pages.notice;

  @override
  int get snapshotEpoch => _pages.snapshotEpoch;

  @override
  void loadMore() => _pages.loadMore();

  @override
  void retry() => _pages.retry();

  @override
  void refresh() => _pages.refresh();

  @override
  Future<PlaybackOutcome> playTrack(TrackUI track) =>
      _ref.read(libraryActionsProvider).playStatsTrack(track);

  void _onPages() {
    final rows = _pages.rows;
    if (rows == null) {
      _forgetRows();
    } else if (_cards == null || rows.length != _entries.length) {
      _entries = rows;
      _rebuild();
      _watchLoaded();
    }
    notifyListeners();
  }

  void _forgetRows() {
    _cancelWatch();
    _entries = const [];
    _cards = null;
    _current = null;
    _known = 0;
  }

  void _rebuild() {
    final n = _known;
    _cards = [
      ...rankedCards(_entries.sublist(0, n), _current),
      ...rankedCards(_entries.sublist(n), null, firstRank: n + 1),
    ];
  }

  void _watchLoaded() {
    _cancelWatch();
    if (_entries.isEmpty) return;
    final ids = [for (final e in _entries) e.entity];
    // A cancelled subscription delivers nothing, so no staleness check is
    // needed in the listener.
    _watch = _ref
        .read(listeningStatsRepositoryProvider)
        .watchCurrent(
          trackUuids: [
            for (final e in ids)
              if (e is TrackUI) e.uuidId,
          ],
          artistIds: [
            for (final e in ids)
              if (e is ArtistUI) e.id,
          ],
          albumIds: [
            for (final e in ids)
              if (e is AlbumUI) e.id,
          ],
        )
        .listen((current) {
          _current = current;
          _known = _entries.length;
          _rebuild();
          notifyListeners();
        }, onError: (Object _) {});
  }

  void _cancelWatch() {
    unawaited(_watch?.cancel());
    _watch = null;
  }

  @override
  void dispose() {
    _cancelWatch();
    _pages.dispose();
    super.dispose();
  }
}
