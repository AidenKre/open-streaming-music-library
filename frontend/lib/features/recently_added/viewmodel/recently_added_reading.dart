import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/recently_added_item.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/collection_marks.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/today.dart';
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

  /// Whether a whole library sync has ended on this device. Null while that is
  /// not known.
  bool? hasSynced,

  /// Whether people use touch here, where nothing can hover over an item.
  bool alwaysShowsRowMenu,

  /// Of the list that Play and Shuffle take.
  ListPlay play,
  bool isOffline,
  SyncLine syncLine,
  int nowUtcMs,
});

extension RecentlyAddedPlayed on RecentlyAddedReading {
  /// The list that Play and Shuffle take.
  ListQuery get playedQuery => _playedQueryOf(lists, shown.tab);
}

ListQuery _playedQueryOf(
  Map<MediaKind, RecentlyAddedListReading> lists,
  MediaKind? tab,
) => lists[tab ?? MediaKind.tracks]!.key.query;

/// The view model watches this and [recentlyAddedOfflineProvider] only, so that
/// no change reaches it while its page is not drawn (see `keepWhileOpen`).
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
      // The words for a time change with the day.
      ref.watch(todayProvider);
      return (
        shown: shown,
        lists: lists,
        tracks: watchTrackMarks(ref, [
          for (final list in lists.values)
            for (final item in list.rows.items)
              if (item case RecentlyAddedTrack(:final track)) track,
        ]),
        count: ref
            .watch(
              listCountProvider(
                lists[tab ?? MediaKind.albums]!.key.query.unordered,
              ),
            )
            .value,
        hasMusic: ref.watch(libraryHasMusicProvider),
        hasSynced: ref.watch(libraryCatalogSyncedProvider).value,
        play: watchPlayOfList(
          ref,
          QueryList(_playedQueryOf(lists, tab).unordered),
        ),
        isOffline: ref.watch(recentlyAddedOfflineProvider),
        alwaysShowsRowMenu: ref
            .watch(capabilitiesProvider)
            .showsRowMenuButtonAlways,
        syncLine: ref.watch(syncLineProvider),
        nowUtcMs: ref.watch(clockProvider).nowUtcMs(),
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
