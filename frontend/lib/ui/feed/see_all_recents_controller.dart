import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/browse_filters.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/recently_played_repository.dart';
import 'package:frontend/repositories/recents_snapshot_pager.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/snapshot_paging_controller.dart';
import 'package:frontend/ui/browse_filter_controller.dart';
import 'package:frontend/ui/feed/feed.dart';

/// See all's input and presentation state.
abstract interface class SeeAllRecentsControls implements Listenable {
  /// See all's own Downloaded chip (`manual`), seeded from Home's value.
  BrowseFilters get filters;

  /// The user tapped the chip: an explicit refresh.
  void setDownloaded(bool value);

  /// The loaded rows of the current snapshot, in snapshot order; null until
  /// its first page arrives.
  List<FeedEntity>? get entities;

  /// Another page can be loaded.
  bool get hasMore;

  /// The last page request failed; [retry] repeats it. Loaded rows stay.
  bool get failed;

  /// Which notice to show: [SnapshotStaleness.fresh] shows none.
  SnapshotStaleness get notice;

  /// Bumped for every new snapshot (entry, Refresh, chip change); the view
  /// resets its scroll position when it changes.
  int get snapshotEpoch;

  /// Loads the next page (no-op while one is in flight or none is left).
  void loadMore();

  /// Repeats the failed request.
  void retry();

  /// Captures a new snapshot.
  void refresh();

  /// A track card tap: a new single-track queue and one track click.
  Future<PlaybackOutcome> playTrack(TrackUI track);

  void dispose();
}

typedef SeeAllRecentsFactory =
    SeeAllRecentsControls Function({required bool initialDownloaded});

/// Creates the See all page's controller (page-scoped: the page creates it
/// on entry and disposes it on close). Override in tests.
final seeAllRecentsControllerFactoryProvider = Provider<SeeAllRecentsFactory>(
  (ref) =>
      ({required initialDownloaded}) =>
          SeeAllRecentsController(ref, initialDownloaded: initialDownloaded),
);

class SeeAllRecentsController extends ChangeNotifier
    implements SeeAllRecentsControls {
  SeeAllRecentsController(this._ref, {required bool initialDownloaded}) {
    _filters = _ref.read(browseFilterControllerFactoryProvider)(
      policy: OfflineFilterPolicy.manual,
      initial: initialDownloaded,
    );
    _pages.addListener(notifyListeners);
    _filters.addListener(refresh);
    refresh();
  }

  final Ref _ref;
  late final BrowseFilterControls _filters;
  late final RecentsSnapshotPager _pager = _ref.read(
    recentsSnapshotPagerProvider,
  );
  late final _pages = SnapshotPagingController<ResolvedRecent, RecentRef>(
    pageSize: 50,
    capture: (_) async =>
        (await _pager.capture(downloadedOnly: filters.downloaded), null),
    readPage: _pager.page,
    watchRows: (token, rows) =>
        _pager.watchLoaded(token, [for (final row in rows) row.ref]),
    watchFreshness: _pager.watchFreshness,
  );

  @override
  BrowseFilters get filters => _filters.filters;

  @override
  void setDownloaded(bool value) => _filters.setDownloaded(value);

  @override
  List<FeedEntity>? get entities => switch (_pages.rows) {
    null => null,
    final rows => [for (final row in rows) ?feedEntityOf(row.entity)],
  };

  @override
  bool get hasMore => _pages.hasMore;

  @override
  bool get failed => _pages.failed;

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
      _ref.read(libraryActionsProvider).playRecentTrack(track);

  @override
  void dispose() {
    _filters.removeListener(refresh);
    _filters.dispose();
    _pages.dispose();
    super.dispose();
  }
}
