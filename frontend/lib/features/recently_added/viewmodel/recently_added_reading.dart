import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/recently_added_item.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/collection_marks.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/track_marks.dart';
import 'package:riverpod/riverpod.dart';

/// What is shown: the first rows of every kind when [tab] is null, else the
/// list of [tab] by [sort], of which [hasOnlyFirstRows] shows no more than its
/// section of All.
typedef RecentlyAddedShown = ({
  MediaKind? tab,
  LibrarySort sort,
  LibraryFilter filter,
  bool hasOnlyFirstRows,
});

/// The list of [query], of which [atMost] so many rows are read; null: page by
/// page, all of them.
typedef RecentlyAddedListKey = ({ListQuery query, int? atMost});

/// A list and what has been read of it.
typedef RecentlyAddedListReading = ({
  RecentlyAddedListKey key,
  PagedRows<RecentlyAddedItem> rows,

  /// Those of the artists or albums in [rows], by their id.
  Map<String, CollectionMarks> collections,
});

/// What the app knows now of what was added lately.
typedef RecentlyAddedReading = ({
  RecentlyAddedShown shown,

  /// By their kind: every one for All, else that of the tab.
  Map<MediaKind, RecentlyAddedListReading> lists,

  /// Those of the tracks and singles in [lists], by their uuid.
  Map<String, TrackMarks> tracks,
  int? count,

  /// Whether the library has a track, whatever the filter; true when that
  /// cannot be read. Null while it is not known.
  bool? hasMusic,

  /// Whether anything Play would play can play now. Null while that is not
  /// known.
  bool? canPlay,
  bool isOffline,

  /// Offline, or the server gives this device nothing.
  bool onlyDownloadsPlay,

  /// Whether people use touch here, where nothing can hover over an item.
  bool alwaysShowsRowMenu,
  SyncLine syncLine,
});

extension RecentlyAddedPlayed on RecentlyAddedReading {
  /// The list that Play and Shuffle take.
  ListQuery get playedQuery => lists[shown.tab ?? MediaKind.tracks]!.key.query;
}

/// The view model watches this, [recentlyAddedOfflineProvider] and
/// [recentlyAddedFrontProvider] only, beside the clock, so that no change
/// reaches it while its page is not drawn (see `keepWhileOpen`).
final recentlyAddedReadingProvider = Provider.autoDispose
    .family<RecentlyAddedReading, RecentlyAddedShown>((ref, shown) {
      final (:tab, :sort, :filter, :hasOnlyFirstRows) = shown;
      final lists = {
        for (final kind in tab == null ? MediaKind.values : [tab])
          kind: _readList(ref, (
            query: ListQuery(kind: kind, sort: sort, filter: filter),
            atMost: tab == null || hasOnlyFirstRows ? kind._firstRows : null,
          )),
      };
      // The order does not matter to a number, nor to whether anything plays.
      ListQuery every(MediaKind kind) => ListQuery(kind: kind, filter: filter);
      return (
        shown: shown,
        lists: lists,
        tracks: watchTrackMarks(ref, [
          for (final list in lists.values)
            for (final item in list.rows.items)
              if (item case RecentlyAddedTrack(:final track)) track,
        ]),
        count: ref
            .watch(listCountProvider(every(tab ?? MediaKind.albums)))
            .value,
        hasMusic: switch (ref.watch(libraryTrackCountProvider)) {
          AsyncValue(value: final count?) => count > 0,
          AsyncValue(hasError: true) => true,
          _ => null,
        },
        canPlay: ref.watch(
          canPlayListProvider(QueryList(every(tab ?? MediaKind.tracks))),
        ),
        isOffline: ref.watch(recentlyAddedOfflineProvider),
        onlyDownloadsPlay: ref.watch(streamsUnavailableNowProvider),
        alwaysShowsRowMenu: ref
            .watch(capabilitiesProvider)
            .showsRowMenuButtonAlways,
        syncLine: ref.watch(syncLineProvider),
      );
    });

extension on MediaKind {
  /// How many rows a section shows at most.
  int get _firstRows => switch (this) {
    MediaKind.artists || MediaKind.albums => 5,
    MediaKind.singles => 4,
    MediaKind.tracks => 8,
  };
}

RecentlyAddedListReading _readList(Ref ref, RecentlyAddedListKey key) {
  final rows = ref.watch(recentlyAddedRowsProvider(key)).rows;
  return (
    key: key,
    rows: rows,
    collections: watchCollectionMarks(ref, [
      for (final added in rows.items) added.item,
    ]),
  );
}

/// The rows of a list in its order, live. One with an `atMost` is never to be
/// asked for more.
final recentlyAddedRowsProvider = Provider.autoDispose
    .family<PagedWindow<RecentlyAddedItem>, RecentlyAddedListKey>((ref, list) {
      final library = ref.watch(browseRepositoryProvider);
      return startPagedWindow(
        ref,
        ({required limit}) =>
            library.watchRecentlyAdded(list.query, limit: limit),
        pageSize: list.atMost ?? 50,
      );
    });

final recentlyAddedOfflineProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(offlineModeProvider),
);

/// Another value each time [page], or Home when it is null, comes back to the
/// front, on its own or with the app.
final recentlyAddedFrontProvider = Provider.autoDispose
    .family<Object, Destination?>(
      (ref, page) => (
        isAppInFront: ref.watch(appIsInFrontProvider),
        count: ref.watch(
          navigationProvider.select(
            (navigation) => page == null
                ? navigation.rootFrontCountOf(ShellTab.home)
                : navigation.frontCountOf(page),
          ),
        ),
      ),
    );
