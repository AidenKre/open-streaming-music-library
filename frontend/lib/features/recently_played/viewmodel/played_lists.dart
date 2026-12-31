import 'package:frontend/features/recently_played/viewmodel/recently_played_place.dart';
import 'package:frontend/models/app/page_arrivals.dart';
import 'package:frontend/models/browse_filters.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/recently_played_repository.dart';
import 'package:frontend/repositories/recents_snapshot_pager.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/snapshot_paging_controller.dart';
import 'package:riverpod/riverpod.dart';

/// The syncs that bring what was played: the listens, and the library they are
/// of.
const playedSyncJobs = [SyncJob.history, SyncJob.library];

/// The Downloaded filter of one place, and a snapshot of every kind it lists.
/// All kinds take a new one together, also when only one of them has expired.
class PlayedLists {
  /// Takes the first snapshots at once. [onChange] hears of every later change.
  PlayedLists(
    this._place, {
    required RecentsSnapshotPager pager,
    required bool isOffline,
    required void Function() onChange,
  }) : _pager = pager,
       _onChange = onChange,
       _filters = _firstFilters(_place) {
    if (isOffline) _filters = _filters.wentOffline();
    for (final kind in _place.kinds) {
      final pages = _pages[kind] = _pagesOf(kind);
      pages.addListener(() => _onPages(pages));
    }
    renew();
  }

  final RecentlyPlayedPlace _place;
  final RecentsSnapshotPager _pager;
  final void Function() _onChange;
  final _pages =
      <MediaKind, SnapshotPagingController<ResolvedRecent, RecentRef>>{};
  BrowseFilters _filters;

  /// What [setLastSyncs] was given last; null before the first time.
  LastSyncs? _syncs;

  /// The snapshots shown when the last of [playedSyncJobs] ended for the first
  /// time, which may lack what it brought.
  var _early = <HistorySnapshotToken>[];

  /// Whether the rows of [kind] are of one of these.
  bool isEarly(MediaKind kind) => _early.contains(_pages[kind]!.token);

  static BrowseFilters _firstFilters(RecentlyPlayedPlace place) =>
      switch (place) {
        RecentlyPlayedPagePlace(:final downloadedOnly) => BrowseFilters(
          downloaded: downloadedOnly,
        ),
        // The page around a section knows of the connection.
        RecentlyPlayedSectionPlace() => const BrowseFilters(
          policy: OfflineFilterPolicy.manual,
        ),
      };

  SnapshotPagingController<ResolvedRecent, RecentRef> _pagesOf(MediaKind kind) {
    // Reading the plays costs a pass over the whole history.
    final withPlays = kind == MediaKind.artists;
    return SnapshotPagingController(
      pageSize: switch (_place) {
        RecentlyPlayedOverview() => RecentlyPlayedOverview.sectionLength(kind),
        RecentlyPlayedSectionPlace() || RecentlyPlayedFullList() => 50,
      },
      capture: (_) async => (
        await _pager.capture(downloadedOnly: isDownloadedOnly, kind: kind),
        null,
      ),
      readPage: (token, after, limit) =>
          _pager.page(token, after, limit, withPlays: withPlays),
      watchRows: (token, rows) => _pager.watchLoaded(token, [
        for (final row in rows) row.ref,
      ], withPlays: withPlays),
      onExpired: renew,
    );
  }

  void _onPages(SnapshotPagingController<ResolvedRecent, RecentRef> pages) {
    // Nothing is left to scroll to the end of, so the next rows are asked for
    // here when all that were loaded have left the library.
    if (pages.rows?.isEmpty ?? false) pages.loadMore();
    _onChange();
  }

  bool get isDownloadedOnly => _filters.downloaded;

  /// Whether the user wants only what is downloaded. Not when the filter is on
  /// for no other reason than that the device is offline.
  bool get wantsDownloadedOnly =>
      _filters.downloaded && !_filters.downloadedByOffline;

  SnapshotPagingController<ResolvedRecent, RecentRef> operator [](
    MediaKind kind,
  ) => _pages[kind]!;

  /// Takes new snapshots. The rows stay until as many of the new ones are read.
  void renew() {
    for (final pages in _pages.values) {
      pages.renew();
    }
  }

  void setDownloadedOnly(bool value) =>
      _setFilters(_filters.userSetDownloaded(value));

  void setOffline(bool isOffline) =>
      _setFilters(isOffline ? _filters.wentOffline() : _filters.cameOnline());

  /// Takes new snapshots after a sync that ended: a section after each, so
  /// that it takes in newer listens. A page keeps its order, and takes them
  /// only for a sync that can have brought the first rows: one that ended while
  /// nothing is shown, and the first one on this device. The oldest listens
  /// come first, so a list read during that has only those.
  void setLastSyncs(LastSyncs now) {
    final before = _syncs;
    _syncs = now;
    if (before == null) return;
    final ended = [
      for (final job in playedSyncJobs)
        if (now.endedAt[job] != before.endedAt[job]) job,
    ];
    final isFirst = ended.any((job) => before.endedAt[job] == null);
    if (isFirst && playedSyncJobs.every(now.endedAt.containsKey)) {
      _early = [for (final pages in _pages.values) ?pages.token];
    }
    final takesLaterSyncs = _place is RecentlyPlayedSectionPlace || _isEmpty;
    if (isFirst || ended.isNotEmpty && takesLaterSyncs) renew();
  }

  bool get _isEmpty =>
      _pages.values.every((pages) => pages.rows?.isEmpty ?? false);

  void _setFilters(BrowseFilters filters) {
    final hasOtherRows = filters.downloaded != isDownloadedOnly;
    _filters = filters;
    if (!hasOtherRows) return;
    for (final pages in _pages.values) {
      pages.refresh();
    }
  }

  /// Reads again what could not be read, from where it failed.
  void retry() {
    for (final pages in _pages.values) {
      pages.retry();
    }
  }

  void pause() {
    for (final pages in _pages.values) {
      pages.pause();
    }
  }

  void resume() {
    for (final pages in _pages.values) {
      pages.resume();
    }
  }

  void dispose() {
    for (final pages in _pages.values) {
      pages.dispose();
    }
  }
}

/// The lists of a place. It tells its listeners each time what they show
/// changes, and is never built again, so that no rows are lost by that.
final playedListsProvider = Provider.autoDispose
    .family<PlayedLists, RecentlyPlayedPlace>((ref, place) {
      final lists = PlayedLists(
        place,
        pager: ref.watch(recentsSnapshotPagerProvider),
        isOffline: ref.read(offlineModeProvider),
        onChange: ref.notifyListeners,
      );
      ref
        ..onCancel(lists.pause)
        ..onResume(lists.resume)
        ..onDispose(lists.dispose)
        ..listen(
          offlineModeProvider,
          (_, isOffline) => lists.setOffline(isOffline),
        )
        // The lists keep the last value: a listener that was paused hears only
        // of the last change.
        ..listen(lastSyncsProvider, (_, syncs) {
          if (syncs.value case final now?) lists.setLastSyncs(now);
        }, fireImmediately: true);
      if (place is RecentlyPlayedPagePlace) {
        listenForArrivals(ref, place.destination, lists.renew);
      }
      return lists;
    });
