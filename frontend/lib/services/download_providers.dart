import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/database/database.dart' show DownloadCounts;
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/playable_list_repository.dart';
import 'package:frontend/services/app_files_directory.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/download/download_reconciliation_service.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/services/queue_warm_service.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/storage/owned_file_cleanup_providers.dart';
import 'package:riverpod/riverpod.dart';

/// Built per scope over the scope's client and the startup-resolved directory.
final localCoverArtStoreProvider = Provider<LocalCoverArtStore>((ref) {
  return LocalCoverArtStore(
    ref.read(coverArtDirectoryProvider),
    ref.read(apiClientProvider),
    isSignedOut: () =>
        ref.read(sessionServiceProvider).serverBlocked.value ==
        ServerBlockedReason.signedOut,
  );
});

/// The directory where locally stored cover art lives, resolved once at
/// startup and overridden there.
final coverArtDirectoryProvider = Provider<Directory>((ref) {
  throw UnimplementedError('coverArtDirectoryProvider must be overridden');
});

final downloadDirectoryProvider = Provider<Future<Directory> Function()>((ref) {
  return appFilesDirectoryFor(ref.read(capabilitiesProvider));
});

final downloadManagerProvider = Provider<DownloadManager>((ref) {
  var providerDisposed = false;
  final manager = DownloadManager(
    db: ref.read(databaseProvider),
    apiClient: ref.read(apiClientProvider),
    coverArtStore: ref.read(localCoverArtStoreProvider),
    directoryProvider: ref.read(downloadDirectoryProvider),
    ownedFileCleanup: ref.read(ownedFileCleanupProvider),
    onOwnedCleanupPending: () {
      if (!providerDisposed) {
        ref.read(ownedFileCleanupRunnerProvider).request('owned cleanup kept');
      }
    },
    warmService: ref.read(queueWarmServiceProvider),
    streamQualityFn: () => ref.read(streamQualityProvider),
    codecSupportFn: () => ref.read(codecSupportProvider),
    isOfflineFn: () => providerDisposed ? true : ref.read(offlineModeProvider),
    onNetworkFailure: () {
      if (providerDisposed) return;
      ref.read(offlineModeProvider.notifier).enterOffline();
    },
  );
  ref.listen<AsyncValue<TrackSyncState>>(trackSyncProvider, (previous, next) {
    final previousValue = previous?.value;
    final nextValue = next.value;
    if (nextValue == null) return;
    final previousVersion = previousValue?.downloadMutationVersion ?? 0;
    if (nextValue.downloadMutationVersion <= previousVersion) return;
    final deletedUuids = nextValue.deletedTrackUuids;
    if (deletedUuids.isEmpty) return;
    unawaited(
      manager.deleteDownloadsForUuids(deletedUuids).catchError((
        Object error,
        StackTrace stackTrace,
      ) {
        developer.log(
          'Failed to clean up downloads for sync tombstones',
          name: 'download_providers',
          error: error,
          stackTrace: stackTrace,
        );
      }),
    );
  });
  // The next verification resumes downloads withheld while the server was not
  // verified, including a verification reached by the
  // gate's own retry, which fires no recovery edge.
  final verifiedSub = ref.read(serverBindingGateProvider).states.listen((s) {
    if (!providerDisposed && s is BindingVerified) manager.resumeIfPaused();
  });
  ref.onDispose(() {
    providerDisposed = true;
    unawaited(verifiedSub.cancel());
    manager.dispose();
  });
  return manager;
});

/// Watches the download manager so widgets rebuild whenever the queue
/// changes. Returning the manager itself keeps the API consistent with the
/// rest of the app — consumers always reach into `state` for data.
final downloadManagerListenableProvider =
    ChangeNotifierProvider<DownloadManager>(
      (ref) => ref.watch(downloadManagerProvider),
    );

/// Reconciles stale local download paths against the filesystem. Triggered
/// at app startup and on app resume — see `_FrontendState` in `main.dart`.
final downloadReconciliationServiceProvider =
    Provider<DownloadReconciliationService>((ref) {
      final manager = ref.read(downloadManagerProvider);
      return DownloadReconciliationService(
        db: ref.read(databaseProvider),
        statusReader: manager.statusReader,
        startRun: () =>
            ref.read(lastSyncsProvider.notifier).start(SyncJob.downloadCheck),
      );
    });

/// The downloads that play, counted again whenever one is added or deleted.
final downloadedStatsProvider = StreamProvider<DownloadsUsage>(
  (ref) => ref.watch(databaseProvider).watchDownloadedStats(),
);

/// Bumps every time a track is downloaded or deleted, so derived providers
/// (album/artist downloaded badges) can revalidate.
final downloadStatusVersionProvider = StreamProvider<int>((ref) {
  final manager = ref.watch(downloadManagerProvider);
  final controller = StreamController<int>();
  controller.add(manager.downloadStatusVersion.value);
  void listener() => controller.add(manager.downloadStatusVersion.value);
  manager.downloadStatusVersion.addListener(listener);
  ref.onDispose(() {
    manager.downloadStatusVersion.removeListener(listener);
    unawaited(controller.close());
  });
  return controller.stream;
});

/// How many downloads of each album and artist wait or run. One pass over the
/// queue for all rows and cards that ask.
final _unfinishedDownloadsProvider = Provider<_UnfinishedDownloads>((ref) {
  final jobs = ref.watch(downloadManagerListenableProvider).state.jobs;
  final byAlbum = <int, int>{};
  final byArtist = <int, int>{};
  for (final job in jobs.where((job) => job.isPending)) {
    final TrackUI(:albumId, :artistId) = job.track;
    if (albumId != null) byAlbum[albumId] = (byAlbum[albumId] ?? 0) + 1;
    if (artistId != null) byArtist[artistId] = (byArtist[artistId] ?? 0) + 1;
  }
  return _UnfinishedDownloads(byAlbum: byAlbum, byArtist: byArtist);
});

/// An album or artist without one is absent.
final class _UnfinishedDownloads extends ValueEqual {
  const _UnfinishedDownloads({required this.byAlbum, required this.byArtist});

  final Map<int, int> byAlbum;
  final Map<int, int> byArtist;

  @override
  List<Object?> get fields => [byAlbum, byArtist];
}

/// How many downloads of a collection wait or run.
final unfinishedDownloadsProvider = Provider.autoDispose
    .family<int, CollectionScope>((ref, collection) {
      final unfinished = ref.watch(_unfinishedDownloadsProvider);
      return switch (collection) {
            AlbumScope(:final albumId) => unfinished.byAlbum[albumId],
            ArtistScope(:final artistId) => unfinished.byArtist[artistId],
          } ??
          0;
    });

/// True iff any queued/active jobs belong to the given album.
final albumIsDownloadingProvider = Provider.family<bool, int>(
  (ref, albumId) =>
      ref.watch(_unfinishedDownloadsProvider).byAlbum.containsKey(albumId),
);

/// True iff any queued/active jobs belong to the given artist.
final artistIsDownloadingProvider = Provider.family<bool, int>(
  (ref, artistId) =>
      ref.watch(_unfinishedDownloadsProvider).byArtist.containsKey(artistId),
);

/// Recomputes the calling count map when a sync or a single-track refresh
/// finishes: the catalog it counts may have gained or lost tracks.
/// Once per finished run, never per synced page.
void _recomputeAfterSync(Ref ref) {
  ref.listen<AsyncValue<TrackSyncState>>(trackSyncProvider, (prev, next) {
    if (prev?.value?.isSyncing == true && next.value?.isSyncing == false) {
      ref.invalidateSelf();
    }
  });
}

/// Download counts for every album, batched into ONE grouped query and
/// recomputed once per download-status change and once per finished sync.
/// Cards read their own slice via [albumDownloadCountsProvider] instead of
/// each issuing its own query.
final _albumDownloadCountsMapProvider =
    FutureProvider<Map<int, DownloadCounts>>((ref) async {
      ref.watch(downloadStatusVersionProvider);
      _recomputeAfterSync(ref);
      return ref.watch(databaseProvider).getAllAlbumDownloadCounts();
    });

final _artistDownloadCountsMapProvider =
    FutureProvider<Map<int, DownloadCounts>>((ref) async {
      ref.watch(downloadStatusVersionProvider);
      _recomputeAfterSync(ref);
      return ref.watch(databaseProvider).getAllArtistDownloadCounts();
    });

/// [id]'s counts in [read]. While they are counted again it has the last known
/// ones.
AsyncValue<({int downloaded, int total})?> _countsOf(
  AsyncValue<Map<int, DownloadCounts>> read,
  int id,
) => switch (read.value) {
  final map? => AsyncData(_sliceCounts(map, id)),
  null => read.whenData((map) => _sliceCounts(map, id)),
};

/// [id]'s counts, or null when the map has no entry (unknown, not 0/0).
({int downloaded, int total})? _sliceCounts(
  Map<int, DownloadCounts> map,
  int id,
) {
  final entry = map[id];
  if (entry == null) return null;
  return (downloaded: entry.downloaded, total: entry.total);
}

/// DB-backed (downloaded, total) counts for an album; refreshes on each
/// completed/deleted download and each finished sync. Backed by the batched
/// map provider.
final albumDownloadCountsProvider =
    Provider.family<AsyncValue<({int downloaded, int total})?>, int>(
      (ref, albumId) =>
          _countsOf(ref.watch(_albumDownloadCountsMapProvider), albumId),
    );

/// DB-backed (downloaded, total) counts for an artist; refreshes on each
/// completed/deleted download and each finished sync. Backed by the batched
/// map provider.
final artistDownloadCountsProvider =
    Provider.family<AsyncValue<({int downloaded, int total})?>, int>(
      (ref, artistId) =>
          _countsOf(ref.watch(_artistDownloadCountsMapProvider), artistId),
    );

/// Whether [LibraryScope] can play/queue now and what its download actions
/// offer: the one enablement predicate of a scope; that of a whole list is
/// [canPlayListProvider].
///
/// Album/artist scopes read the batched count maps above (one grouped query
/// for every card, recomputed per download event and per finished sync),
/// never a per-card resolution. Unknown is not zero: while the map loads, or
/// when it has no entry for the scope, the result is `unknown`.
/// Track scopes are computed from the rows' own download state.
///
/// Auto-dispose and keyed by value-equal scopes, so rebuilt cards reuse one
/// element instead of leaking one per rebuild.
final playbackAvailabilityProvider = Provider.autoDispose
    .family<PlaybackAvailability, LibraryScope>((ref, scope) {
      // Under a failed server check a track that is not downloaded shows what
      // it shows offline.
      final offline = ref.watch(streamsUnavailableNowProvider);
      final DownloadCounts? counts;
      switch (scope) {
        case AlbumScope(:final albumId):
          final map = ref.watch(_albumDownloadCountsMapProvider).value;
          if (map == null) {
            return PlaybackAvailability.unknown(offline: offline);
          }
          counts = map[albumId];
        case ArtistScope(:final artistId):
          final map = ref.watch(_artistDownloadCountsMapProvider).value;
          if (map == null) {
            return PlaybackAvailability.unknown(offline: offline);
          }
          counts = map[artistId];
        case TrackScope(:final track):
          return ref.watch(codecSupportProvider).availabilityOf([
            track,
          ], offline: offline);
        case TracksScope(:final tracks):
          return ref
              .watch(codecSupportProvider)
              .availabilityOf(tracks, offline: offline);
      }
      if (counts == null) return PlaybackAvailability.unknown(offline: offline);
      final codecs = ref.watch(codecSupportProvider);
      return PlaybackAvailability.of(
        offline: offline,
        downloaded: counts.downloaded,
        total: counts.total,
        undecodable: [
          for (final MapEntry(key: codec, value: n) in counts.codecs.entries)
            if (!codecs.canDecode(codec)) n,
        ].sum,
      );
    });

final _tracksInListProvider = StreamProvider.autoDispose
    .family<TracksInList, PlayableList>(
      (ref, list) =>
          ref.watch(playableListRepositoryProvider).watchTracksIn(list),
    );

/// Whether anything in a list can play now: it has a track and, while streams
/// are unavailable, a downloaded one. Null until that is known.
final canPlayListProvider = Provider.autoDispose.family<bool?, PlayableList>((
  ref,
  list,
) {
  final offline = ref.watch(streamsUnavailableNowProvider);
  final tracks = ref.watch(_tracksInListProvider(list)).value;
  return offline ? tracks?.downloaded : tracks?.any;
});
