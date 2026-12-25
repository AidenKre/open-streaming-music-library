import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/search_text.dart';
import 'package:frontend/services/track_marks.dart';
import 'package:riverpod/riverpod.dart';

/// One item of a library list, as the library holds it.
sealed class LibraryItem {
  const LibraryItem();

  /// No other item of its list has it.
  String get id;
  LibraryScope get scope;
}

final class ArtistItem extends LibraryItem {
  const ArtistItem(this.artist);

  final ArtistUI artist;

  @override
  String get id => '${artist.id}';

  @override
  ArtistScope get scope => ArtistScope(artistId: artist.id);
}

final class AlbumItem extends LibraryItem {
  const AlbumItem(this.album);

  final AlbumUI album;

  @override
  String get id => '${album.id}';

  @override
  AlbumScope get scope =>
      AlbumScope(artistId: album.artistId, albumId: album.id);
}

final class TrackItem extends LibraryItem {
  const TrackItem(this.track);

  final TrackUI track;

  @override
  String get id => track.uuidId;

  @override
  TrackScope get scope => TrackScope(track);
}

/// How an artist or album stands now.
typedef CollectionMarks = ({
  bool canPlay,
  bool isDownloading,

  /// Null while that is not known.
  ({int saved, int total})? savedCounts,
  bool isPlaying,
});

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
    collections: _watchCollectionMarks(ref, rows.items),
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
    shuffle: ref.watch(libraryShuffleProvider),
    syncLine: ref.watch(syncLineProvider),
  );
}

Map<String, CollectionMarks> _watchCollectionMarks(
  Ref ref,
  List<LibraryItem> items,
) {
  final playing = ref.watch(
    currentTrackProvider.select(
      (track) => (artistId: track?.artistId, albumId: track?.albumId),
    ),
  );
  CollectionMarks marksOf(
    CollectionScope scope, {
    required bool isDownloading,
    required ({int downloaded, int total})? counts,
    required bool isPlaying,
  }) => (
    canPlay: ref.watch(playbackAvailabilityProvider(scope)).canPlay,
    isDownloading: isDownloading,
    savedCounts: counts == null
        ? null
        : (saved: counts.downloaded, total: counts.total),
    isPlaying: isPlaying,
  );

  return {
    for (final item in items)
      item.id: ?switch (item) {
        ArtistItem(:final scope, artist: ArtistUI(:final id)) => marksOf(
          scope,
          isDownloading: ref.watch(artistIsDownloadingProvider(id)),
          counts: ref.watch(artistDownloadCountsProvider(id)).value,
          isPlaying: playing.artistId == id,
        ),
        AlbumItem(:final scope, album: AlbumUI(:final id)) => marksOf(
          scope,
          isDownloading: ref.watch(albumIsDownloadingProvider(id)),
          counts: ref.watch(albumDownloadCountsProvider(id)).value,
          isPlaying: playing.albumId == id,
        ),
        TrackItem() => null,
      },
  };
}

/// The rows of a list in its order, read page by page and live.
final libraryRowsProvider = Provider.autoDispose
    .family<PagedWindow<LibraryItem>, ListQuery>((ref, query) {
      final library = ref.watch(browseRepositoryProvider);
      return startPagedWindow(
        ref,
        ({required limit}) => switch (query.kind) {
          MediaKind.artists =>
            library
                .watchArtistRows(query, limit: limit)
                .map((artists) => [for (final a in artists) ArtistItem(a)]),
          MediaKind.albums =>
            library
                .watchAlbumRows(query, limit: limit)
                .map((albums) => [for (final a in albums) AlbumItem(a)]),
          MediaKind.singles || MediaKind.tracks =>
            library
                .watchTrackRows(query, limit: limit)
                .map((tracks) => [for (final t in tracks) TrackItem(t)]),
        },
      );
    });

/// The facts of all artists read so far of a list of artists, by their id.
/// While those of more artists are read, it has the ones from before.
final _artistFactsProvider = StreamProvider.autoDispose
    .family<Map<int, ArtistFacts>, ListQuery>((ref, query) {
      final artists = ref.watch(
        libraryRowsProvider(query).select(
          (window) => _ArtistIds({
            for (final item in window.items)
              if (item case ArtistItem(:final artist)) artist.id,
          }),
        ),
      );
      return ref
          .watch(browseRepositoryProvider)
          .watchArtistFacts(
            artists.ids,
            downloadedOnly: query.filter == LibraryFilter.downloaded,
          );
    });

/// In no order: other places in the list need no other facts.
final class _ArtistIds extends ValueEqual {
  const _ArtistIds(this.ids);

  final Set<int> ids;

  @override
  List<Object?> get fields => [ids];
}

/// The search text of the page. It tells its listeners each time the text
/// became another one.
final librarySearchTextProvider = Provider.autoDispose<SearchText>((ref) {
  final searchText = SearchText(onChanged: (_) => ref.notifyListeners());
  ref.onDispose(searchText.dispose);
  return searchText;
});
