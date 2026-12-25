import 'package:frontend/features/library/viewmodel/library_mode.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/album_file_facts.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/conversion_available_provider.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/browse/library_selection.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/collection_marks.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/search_text.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/track_marks.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now of the library and of the list the page shows.
typedef LibraryReading = ({
  LibraryMode mode,

  /// The shown list.
  ListQuery query,
  PagedRows<LibraryItem> rows,

  /// The marks and facts of the items in [rows], by their id. Those of the
  /// kinds that the list does not hold are empty.
  Map<String, CollectionMarks> collections,
  Map<int, ArtistFacts> artistFacts,
  Map<String, TrackMarks> tracks,

  /// How many rows the list of each tab has; what is not known is not in it.
  Map<MediaKind, int> counts,

  /// Whether anything in the shown list can play. Null while that is not known.
  bool? canPlay,

  /// Whether the device has no connection.
  bool isOffline,

  /// Offline, or the server gives this device nothing.
  bool onlyDownloadsPlay,

  /// Whether people use touch here, where nothing can hover over a row.
  bool alwaysShowsRowMenu,
  LibraryShuffle? shuffle,
  SyncLine syncLine,

  /// Whether the library on this device has no track. Null while that is not
  /// known.
  bool? isLibraryEmpty,

  /// What `libraryCatalogSyncedProvider` gives; null also while the library is
  /// not empty.
  bool? hasSynced,

  /// Whether the Downloaded filter leaves out every row of the shown list.
  /// Null while that is not known.
  bool? isHiddenByFilter,

  /// How many tracks are downloaded; null while that is not known, and unless
  /// the list could not be read.
  int? downloadedCount,
  PickReading pick,
});

/// What a [PickMode] needs beside the lists, and in another mode nothing.
typedef PickReading = ({
  /// Whether what it picks for can be started now.
  bool isOffered,

  /// What a download is queued in; null in a pick to convert.
  String? downloadQuality,

  /// The files of the albums in the rows, in a pick to convert.
  Map<int, AlbumFileFacts> albumFiles,
});

/// Reads the list of [query], shown in [mode], and what the page shows beside
/// it, and has the caller of [ref] built again when any of it changes.
LibraryReading watchLibraryReading(Ref ref, ListQuery query, LibraryMode mode) {
  final rows = ref.watch(libraryRowsProvider(query)).rows;
  final counted = {
    // The order does not matter to a number, nor to whether anything plays.
    for (final kind in MediaKind.values)
      kind: ListQuery(
        kind: kind,
        searchText: query.searchText,
        filter: query.filter,
      ),
  };
  final counts = {
    for (final MapEntry(key: kind, value: list) in counted.entries)
      kind: ?ref.watch(listCountProvider(list)).value,
  };
  final isLibraryEmpty = _whether(
    ref.watch(libraryTrackCountProvider),
    (count) => count == 0,
  );
  return (
    mode: mode,
    query: query,
    rows: rows,
    collections: watchCollectionMarks(ref, rows.items),
    artistFacts: query.kind == MediaKind.artists
        ? ref.watch(_artistFactsProvider(query)).value ?? const {}
        : const {},
    tracks: watchTrackMarks(ref, tracksAmong(rows.items)),
    counts: counts,
    canPlay: ref.watch(canPlayListProvider(QueryList(counted[query.kind]!))),
    isOffline: ref.watch(offlineModeProvider),
    onlyDownloadsPlay: ref.watch(streamsUnavailableNowProvider),
    alwaysShowsRowMenu: ref
        .watch(capabilitiesProvider)
        .showsRowMenuButtonAlways,
    shuffle: ref.watch(libraryShuffleProvider),
    syncLine: ref.watch(syncLineProvider),
    isLibraryEmpty: isLibraryEmpty,
    hasSynced: isLibraryEmpty ?? false
        ? ref.watch(libraryCatalogSyncedProvider).value
        : null,
    isHiddenByFilter: rows.isSettledEmpty ? _watchIsHidden(ref, query) : false,
    downloadedCount: rows.hasOnlyFailed
        ? ref.watch(downloadedTrackCountProvider).value
        : null,
    pick: _watchPick(ref, query, mode),
  );
}

/// Whether [holds] is true of [count]; null while that is read, and false when
/// it cannot be.
bool? _whether(AsyncValue<int> count, bool Function(int count) holds) =>
    switch (count.value) {
      final value? => holds(value),
      null => count.hasError ? false : null,
    };

bool? _watchIsHidden(Ref ref, ListQuery query) {
  if (query.filter != LibraryFilter.downloaded) return false;
  final unfiltered = ListQuery(kind: query.kind, searchText: query.searchText);
  return _whether(
    ref.watch(listCountProvider(unfiltered)),
    (count) => count > 0,
  );
}

PickReading _watchPick(Ref ref, ListQuery query, LibraryMode mode) =>
    switch (mode) {
      BrowseMode() || SelectMode() => (
        isOffered: false,
        downloadQuality: null,
        albumFiles: const {},
      ),
      PickMode(purpose: PickPurpose.download) => (
        isOffered: !ref.watch(offlineModeProvider),
        downloadQuality: ref.watch(downloadQualityProvider),
        albumFiles: const {},
      ),
      PickMode(purpose: PickPurpose.convert) => (
        isOffered: ref.watch(conversionAvailableProvider(null)),
        downloadQuality: null,
        albumFiles: query.kind == MediaKind.albums
            ? ref.watch(_albumFilesProvider(query)).value ?? const {}
            : const {},
      ),
    };

/// The facts of all artists read so far of a list of artists, by their id.
final _artistFactsProvider = StreamProvider.autoDispose
    .family<Map<int, ArtistFacts>, ListQuery>(
      (ref, query) =>
          watchFactsOfArtists(ref, libraryRowsProvider(query), query),
    );

/// The files of all albums read so far of a list of albums, by the id of the
/// album.
final _albumFilesProvider = StreamProvider.autoDispose
    .family<Map<int, AlbumFileFacts>, ListQuery>(
      (ref, query) => watchFileFactsOfAlbums(ref, libraryRowsProvider(query)),
    );

/// The search text of the page.
final librarySearchTextProvider = Provider.autoDispose<SearchText>(
  startSearchText,
);

/// What is picked on the page, on every tab.
final librarySelectionProvider = Provider<LibrarySelection>(
  startLibrarySelection,
);
