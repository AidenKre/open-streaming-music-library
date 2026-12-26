import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/search_match.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/collection_marks.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/search_text.dart';
import 'package:frontend/services/track_marks.dart';
import 'package:riverpod/misc.dart' show ProviderListenable;
import 'package:riverpod/riverpod.dart';

/// The matches of [query], of which [atMost] so many rows are read; null: page
/// by page, all of them.
typedef SearchListKey = ({ListQuery query, int? atMost});

/// A list of matches and what has been read of it.
typedef SearchListReading = ({
  SearchListKey key,
  PagedRows<LibraryItem> rows,

  /// Those of the artists or albums in [rows], by their id.
  Map<String, CollectionMarks> collections,
  Map<int, ArtistFacts> artistFacts,

  /// How many matches there are. Null while that is not known.
  int? count,
});

/// What the app knows now of what is searched for.
typedef SearchReading = ({
  /// Empty when there is no search.
  String text,

  /// Finds the letters of a name that [text] matches.
  LetterMatcher letters,
  LibraryFilter filter,

  /// By their kind, in the order of the page; none without a search.
  Map<MediaKind, SearchListReading> lists,

  /// Those of the tracks and singles in [lists], by their uuid.
  Map<String, TrackMarks> tracks,

  /// Whether the library has a track at all, also one that the filter hides.
  /// True when it cannot be counted; null while it is not known.
  bool? hasMusic,

  /// How many tracks are on this device. Null while that is not known.
  int? downloadedCount,

  /// Whether a complete library sync has ended on this device: only then does
  /// no track here mean an empty library, and no match no results. Null while
  /// that is not known.
  bool? hasSynced,

  /// Whether the lists are empty only because of the filter.
  bool isHiddenByFilter,
  bool isOffline,

  /// Whether people use touch here, where nothing can hover over a row.
  bool alwaysShowsRowMenu,
  SyncLine syncLine,
});

extension SearchFilter on SearchReading {
  bool get isDownloadedOnly => filter == LibraryFilter.downloaded;
}

extension SearchSectionRoom on MediaKind {
  /// How many rows a section of the Search page shows at most.
  int get sectionRows => switch (this) {
    MediaKind.artists => 3,
    MediaKind.albums => 6,
    MediaKind.singles => 4,
    MediaKind.tracks => 5,
  };
}

/// Reads the matches of [text] of every one of [kinds], all of them or, with
/// [hasOnlyFirstRows], those a section has room for, and what stands beside
/// them. Has the caller of [ref] built again when any of it changes.
SearchReading watchSearchReading(
  Ref ref, {
  required String text,
  required LibraryFilter filter,
  required Iterable<MediaKind> kinds,
  required bool hasOnlyFirstRows,
}) {
  final lists = {
    if (text.isNotEmpty)
      for (final kind in kinds)
        kind: _readList(ref, (
          query: ListQuery(
            kind: kind,
            sort: LibrarySort.bestMatch,
            searchText: text,
            filter: filter,
          ),
          atMost: hasOnlyFirstRows ? kind.sectionRows : null,
        )),
  };
  return (
    text: text,
    letters: ref.watch(_letterMatcherProvider(text)),
    filter: filter,
    lists: lists,
    tracks: watchTrackMarks(ref, [
      for (final list in lists.values) ...tracksAmong(list.rows.items),
    ]),
    hasMusic: ref.watch(libraryHasMusicProvider),
    downloadedCount: ref.watch(downloadedTrackCountProvider).value,
    hasSynced: ref.watch(libraryCatalogSyncedProvider).value,
    isHiddenByFilter:
        filter != LibraryFilter.all &&
        lists.values.every((list) => list.rows.loadedEmpty) &&
        lists.keys.any((kind) => _hasMatch(ref, kind, text)),
    isOffline: ref.watch(offlineModeProvider),
    alwaysShowsRowMenu: ref
        .watch(capabilitiesProvider)
        .showsRowMenuButtonAlways,
    syncLine: ref.watch(syncLineProvider),
  );
}

/// It lasts as long as its text is shown, so that a change of the rows does not
/// look through all their names again.
final _letterMatcherProvider = Provider.autoDispose
    .family<LetterMatcher, String>((_, text) => LetterMatcher(text));

SearchListReading _readList(Ref ref, SearchListKey key) {
  final query = key.query;
  final rows = ref.watch(searchRowsOf(key)).rows;
  return (
    key: key,
    rows: rows,
    collections: watchCollectionMarks(ref, rows.items),
    artistFacts: query.kind == MediaKind.artists
        ? ref.watch(_artistFactsProvider(key)).value ?? const {}
        : const {},
    count: ref.watch(listCountProvider(_counted(query))).value,
  );
}

/// The order does not matter to a number, nor to whether anything plays.
ListQuery _counted(ListQuery query) => ListQuery(
  kind: query.kind,
  searchText: query.searchText,
  filter: query.filter,
);

/// Whether anything in the whole library matches [text].
bool _hasMatch(Ref ref, MediaKind kind, String text) {
  final everywhere = ListQuery(kind: kind, searchText: text);
  return (ref.watch(listCountProvider(everywhere)).value ?? 0) > 0;
}

ProviderListenable<PagedWindow<LibraryItem>> searchRowsOf(SearchListKey key) =>
    switch (key) {
      (:final query, atMost: null) => libraryRowsProvider(query),
      (:final query, :final atMost?) => libraryFirstRowsProvider((
        query: query,
        atMost: atMost,
      )),
    };

final _artistFactsProvider = StreamProvider.autoDispose
    .family<Map<int, ArtistFacts>, SearchListKey>(
      (ref, key) => watchFactsOfArtists(ref, searchRowsOf(key), key.query),
    );

/// The search text of the Search page.
final searchTextProvider = Provider.autoDispose<SearchText>(startSearchText);

/// What a See all page lists.
typedef SearchSeeAllList = ({
  MediaKind kind,
  String text,
  LibraryFilter filter,
});

/// What the app knows now of the list of a See all page.
typedef SearchSeeAllReading = ({
  SearchReading found,

  /// Whether anything in the list can play. Null while that is not known.
  bool? canPlay,

  /// Offline, or the server gives this device nothing.
  bool onlyDownloadsPlay,
});

/// The view model of a See all page watches this and [searchOfflineProvider]
/// only, so that no change reaches it while its page is not drawn (see
/// `keepWhileOpen`).
final searchSeeAllReadingProvider = Provider.autoDispose
    .family<SearchSeeAllReading, SearchSeeAllList>((ref, list) {
      final found = watchSearchReading(
        ref,
        text: list.text,
        filter: list.filter,
        kinds: [list.kind],
        hasOnlyFirstRows: false,
      );
      final played = _counted(found.lists.values.single.key.query);
      return (
        found: found,
        canPlay: ref.watch(canPlayListProvider(QueryList(played))),
        onlyDownloadsPlay: ref.watch(streamsUnavailableNowProvider),
      );
    });

final searchOfflineProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(offlineModeProvider),
);
