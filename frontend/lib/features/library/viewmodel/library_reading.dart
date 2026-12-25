import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/playback/media_token_binding.dart';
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
import 'package:frontend/services/track_marks.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now of the library and of the list the page shows.
typedef LibraryReading = ({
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
});

/// Reads the list of [query] and what the page shows beside it, and has the
/// caller of [ref] built again when any of it changes.
LibraryReading watchLibraryReading(Ref ref, ListQuery query) {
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
  return (
    query: query,
    rows: rows,
    collections: watchCollectionMarks(ref, rows.items),
    artistFacts: query.kind == MediaKind.artists
        ? ref.watch(_artistFactsProvider(query)).value ?? const {}
        : const {},
    tracks: watchTrackMarks(ref, [
      for (final item in rows.items)
        if (item case TrackItem(:final track)) track,
    ]),
    counts: {
      for (final MapEntry(key: kind, value: list) in counted.entries)
        kind: ?ref.watch(listCountProvider(list)).value,
    },
    canPlay: ref.watch(canPlayListProvider(QueryList(counted[query.kind]!))),
    isOffline: ref.watch(offlineModeProvider),
    onlyDownloadsPlay: ref.watch(streamsUnavailableNowProvider),
    alwaysShowsRowMenu: ref
        .watch(capabilitiesProvider)
        .showsRowMenuButtonAlways,
    shuffle: ref.watch(libraryShuffleProvider),
    syncLine: ref.watch(syncLineProvider),
  );
}

/// The facts of all artists read so far of a list of artists, by their id.
/// While those of more artists are read, it has the ones from before.
final _artistFactsProvider = StreamProvider.autoDispose
    .family<Map<int, ArtistFacts>, ListQuery>((ref, query) {
      final artistIds = ref.watch(
        libraryRowsProvider(query).select(
          // A set: other places in the list need no other facts.
          (window) => ByContent({
            for (final item in window.items)
              if (item case ArtistItem(:final artist)) artist.id,
          }),
        ),
      );
      return ref
          .watch(browseRepositoryProvider)
          .watchArtistFacts(
            artistIds.value,
            downloadedOnly: query.filter == LibraryFilter.downloaded,
          );
    });

/// The search text of the page. It tells its listeners each time the text
/// became another one.
final librarySearchTextProvider = Provider.autoDispose<SearchText>((ref) {
  final searchText = SearchText(onChanged: (_) => ref.notifyListeners());
  ref.onDispose(searchText.dispose);
  return searchText;
});

/// What is picked on the page, on every tab.
final librarySelectionProvider = Provider<LibrarySelection>(
  startLibrarySelection,
);
