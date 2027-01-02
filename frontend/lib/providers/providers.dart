import 'dart:math' show Random;

import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/api/jobs_api.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/repositories/recently_played_repository.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/clock.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The catalog-sync state machine lives in its own file; re-exported so
// importers keep working.
export 'package:frontend/services/track_sync.dart';

final databaseProvider = Provider<AppDatabase>((ref) {
  throw UnimplementedError('databaseProvider must be overridden');
});

final sharedPreferencesProvider = FutureProvider<SharedPreferences>((ref) {
  return SharedPreferences.getInstance();
});

/// Edits, the single-track refetch and `/changes` pages: every response is
/// checked against the bound instance ([boundApiClientProvider]).
final tracksApiProvider = Provider<TracksApi>(
  (ref) => TracksApi(api: ref.read(boundApiClientProvider)),
);

final jobsApiProvider = Provider<JobsApi>(
  (ref) => JobsApi(api: ref.read(apiClientProvider)),
);

/// The generator every queue shuffle draws from (injected, so tests
/// can seed it).
final queueRandomProvider = Provider<Random>((ref) => Random());

/// Scope-bound: closed (refusing writes) when its session scope is disposed.
final queueRepositoryProvider = Provider<QueueRepository>((ref) {
  final repo = QueueRepository(
    ref.read(databaseProvider),
    random: ref.read(queueRandomProvider),
    clock: ref.read(clockProvider),
  );
  ref.onDispose(repo.close);
  return repo;
});

final browseRepositoryProvider = Provider<BrowseRepository>((ref) {
  return BrowseRepository(ref.read(databaseProvider));
});

/// One track as the library holds it now, by its uuid; null while the library
/// does not have it.
final libraryTrackProvider = StreamProvider.autoDispose
    .family<TrackUI?, String>(
      (ref, uuid) => ref.watch(browseRepositoryProvider).watchTrack(uuid),
    );

/// One artist as the library holds them now, by their id; null while the
/// library does not have them. Offline their cover is one on the device if
/// there is any, as in [albumSummaryProvider] and [artistSummaryProvider].
final libraryArtistProvider = StreamProvider.autoDispose.family<ArtistUI?, int>(
  (ref, id) => ref
      .watch(browseRepositoryProvider)
      .watchArtist(id, downloadedArtFirst: ref.watch(offlineModeProvider)),
);

/// The number of rows of a whole library list, live.
final listCountProvider = StreamProvider.autoDispose.family<int, ListQuery>(
  (ref, query) => ref.watch(browseRepositoryProvider).watchCount(query),
);

/// An album as the library holds it now, with the facts of its tracks; null
/// while the library does not have it.
final albumSummaryProvider = StreamProvider.autoDispose
    .family<AlbumSummary?, AlbumScope>(
      (ref, album) => ref
          .watch(browseRepositoryProvider)
          .watchAlbumSummary(
            album,
            downloadedArtFirst: ref.watch(offlineModeProvider),
          ),
    );

/// An artist as the library holds them now, with the numbers of their albums
/// and singles that the library lists; null while it does not have the artist.
final artistSummaryProvider = StreamProvider.autoDispose
    .family<({ArtistUI artist, int albums, int singles})?, int>((ref, id) {
      final library = ref.watch(browseRepositoryProvider);
      final isOffline = ref.watch(offlineModeProvider);
      // The facts are sent again after every write to the catalog, also one
      // that changes only the artist's name.
      return library.watchArtistFacts([id]).asyncMap((facts) async {
        final own = facts[id];
        final artist = await library
            .watchArtist(id, downloadedArtFirst: isOffline)
            .first;
        if (own == null || artist == null) return null;
        return (
          artist: artist,
          albums: own.albumCount,
          singles: own.singleCount,
        );
      });
    });

/// For a read that gives null while the library does not have the item.
extension LibraryLookup on AsyncValue<Object?> {
  /// Whether the item was looked up and the library does not have it.
  bool get isGone => hasValue && value == null;

  /// Whether the last read failed and nothing was read before. It stays so
  /// while the item is read again.
  bool get hasOnlyFailed => hasError && !hasValue;
}

/// Home's recents read model, built on this scope's database.
final recentlyPlayedRepositoryProvider = Provider<RecentlyPlayedRepository>(
  (ref) => RecentlyPlayedRepository(
    ref.read(databaseProvider),
    ref.read(browseRepositoryProvider),
    clock: ref.read(clockProvider),
  ),
);

final serverBindingRepositoryProvider = Provider<ServerBindingRepository>((
  ref,
) {
  return ServerBindingRepository(ref.read(databaseProvider));
});

/// The scope's API client whose every response is checked against the bound
/// server instance. Network work that changes server state or
/// applies server data uses it (edit outbox, history, single-track refetch;
/// uploads build `UploadsApi` on it).
final boundApiClientProvider = Provider<ApiClient>(
  (ref) => ref
      .watch(apiClientProvider)
      .withInstanceCheck(
        ref.read(serverBindingRepositoryProvider).checkServedBy,
      ),
);
