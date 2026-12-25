import 'package:frontend/features/recently_played/viewmodel/recently_played_place.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/browse_filters.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/repositories/recently_played_repository.dart';
import 'package:frontend/repositories/recents_snapshot_pager.dart';
import 'package:frontend/services/snapshot_paging_controller.dart';
import 'package:riverpod/riverpod.dart';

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
        ..onDispose(lists.dispose)
        ..listen(
          offlineModeProvider,
          (_, isOffline) => lists.setOffline(isOffline),
        );
      if (place is RecentlyPlayedPagePlace) {
        _listenForArrivals(ref, place, lists.renew);
      }
      return lists;
    });

/// Calls [onArrival] each time the page of [place] is opened once more or comes
/// back to the front.
void _listenForArrivals(
  Ref ref,
  RecentlyPlayedPagePlace place,
  void Function() onArrival,
) {
  final page = place.destination;
  ({int opened, int inFront}) countsIn(NavigationState navigation) => (
    opened: [
      for (final tab in ShellTab.values)
        ...navigation.stackOf(tab).where((open) => open == page),
    ].length,
    inFront: navigation.frontCountOf(page),
  );

  var before = countsIn(ref.read(navigationProvider));
  ref.listen(navigationProvider, (_, navigation) {
    final now = countsIn(navigation);
    final hasArrived =
        now.opened > before.opened || now.inFront > before.inFront;
    before = now;
    if (hasArrived) onArrival();
  });
}
