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
  ref.listen(offlineModeProvider, (_, isOffline) {
    if (isOffline) manager.endUnansweredRequests();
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
        appFiles: ref.read(downloadDirectoryProvider),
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

/// The albums and artists with a track whose download waits or runs. One pass
/// over the queue for all rows and cards that ask.
final _downloadingCollectionsProvider = Provider<_DownloadingCollections>((
  ref,
) {
  final jobs = ref.watch(downloadManagerListenableProvider).state.jobs;
  final tracks = [
    for (final job in jobs)
      if (job.isPending) job.track,
  ];
  return _DownloadingCollections(
    albumIds: {for (final track in tracks) ?track.albumId},
    artistIds: {for (final track in tracks) ?track.artistId},
  );
});

final class _DownloadingCollections extends ValueEqual {
  const _DownloadingCollections({
    required this.albumIds,
    required this.artistIds,
  });

  final Set<int> albumIds;
  final Set<int> artistIds;

  @override
  List<Object?> get fields => [albumIds, artistIds];
}

/// Counts the downloads that wait or run of the tracks that deleting the
/// downloads of a scope acts on. Those of an album or artist are read from the
/// library: a job has its track as it was when the job was made.
final countUnfinishedDownloadsProvider =
    Provider<Future<int> Function(LibraryScope scope)>(
      (ref) => (scope) async {
        final downloads = ref.read(downloadManagerProvider);
        final tracks = await ref
            .read(browseRepositoryProvider)
            .getTracksForScope(scope, offline: false);
        final uuids = {for (final track in tracks) track.uuidId};
        return downloads.state.jobs
            .where((job) => job.isPending && uuids.contains(job.uuidId))
            .length;
      },
    );

/// True iff any queued/active jobs belong to the given album.
final albumIsDownloadingProvider = Provider.family<bool, int>(
  (ref, albumId) =>
      ref.watch(_downloadingCollectionsProvider).albumIds.contains(albumId),
);

/// True iff any queued/active jobs belong to the given artist.
final artistIsDownloadingProvider = Provider.family<bool, int>(
  (ref, artistId) =>
      ref.watch(_downloadingCollectionsProvider).artistIds.contains(artistId),
);

/// Recomputes the calling counts when a sync or a single-track refresh
/// finishes: the catalog they count may have gained or lost tracks.
/// Once per finished run, never per synced page.
void _recomputeAfterSync(Ref ref) {
  ref.listen<AsyncValue<TrackSyncState>>(trackSyncProvider, (prev, next) {
    if (prev?.value?.isSyncing == true && next.value?.isSyncing == false) {
      ref.invalidateSelf();
    }
  });
}

/// Reads the counts of all ids that are asked for in one turn together. What a
/// finished download or sync has counted again asks in one turn.
final class _CountReads {
  _CountReads(this._read);

  final Future<Map<int, DownloadCounts>> Function(Set<int> ids) _read;
  var _asked = <int>{};
  Future<Map<int, DownloadCounts>>? _next;

  /// Null when the library has no track of [id].
  Future<DownloadCounts?> of(int id) async {
    _asked.add(id);
    final counts = await (_next ??= Future.microtask(() {
      final ids = _asked;
      _asked = {};
      _next = null;
      return _read(ids);
    }));
    return counts[id];
  }
}

final _albumCountReadsProvider = Provider<_CountReads>(
  (ref) => _CountReads(ref.watch(databaseProvider).albumDownloadCounts),
);

final _artistCountReadsProvider = Provider<_CountReads>(
  (ref) => _CountReads(ref.watch(databaseProvider).artistDownloadCounts),
);

/// The one read of an album's counts, for [albumDownloadCountsProvider] and
/// [playbackAvailabilityProvider], once per download-status change and once per
/// finished sync. Auto-dispose: an album that nothing listens to is not
/// counted. A list listens to all rows it has loaded, also those out of sight.
final _albumCountsProvider = FutureProvider.autoDispose
    .family<DownloadCounts?, int>((ref, albumId) {
      ref.watch(downloadStatusVersionProvider);
      _recomputeAfterSync(ref);
      return ref.watch(_albumCountReadsProvider).of(albumId);
    });

/// The artists' form of [_albumCountsProvider].
final _artistCountsProvider = FutureProvider.autoDispose
    .family<DownloadCounts?, int>((ref, artistId) {
      ref.watch(downloadStatusVersionProvider);
      _recomputeAfterSync(ref);
      return ref.watch(_artistCountReadsProvider).of(artistId);
    });

/// How many tracks the library has of an album, null when it has none. Read
/// again after a finished sync only: a download does not change it.
final albumTrackTotalProvider = FutureProvider.autoDispose.family<int?, int>((
  ref,
  albumId,
) async {
  _recomputeAfterSync(ref);
  return (await ref.watch(_albumCountReadsProvider).of(albumId))?.total;
});

/// The counts in [read]. While they are counted again it has the last known
/// ones.
AsyncValue<({int downloaded, int total})?> _countsOf(
  AsyncValue<DownloadCounts?> read,
) => read.hasValue
    ? AsyncData(_withoutCodecs(read.value))
    : read.whenData(_withoutCodecs);

({int downloaded, int total})? _withoutCodecs(DownloadCounts? counts) =>
    counts == null
    ? null
    : (downloaded: counts.downloaded, total: counts.total);

/// DB-backed (downloaded, total) counts for an album; refreshes on each
/// completed/deleted download and each finished sync. Null when the library has
/// no track of it (unknown, not 0/0).
final albumDownloadCountsProvider = Provider.autoDispose
    .family<AsyncValue<({int downloaded, int total})?>, int>(
      (ref, albumId) => _countsOf(ref.watch(_albumCountsProvider(albumId))),
    );

/// The artists' form of [albumDownloadCountsProvider].
final artistDownloadCountsProvider = Provider.autoDispose
    .family<AsyncValue<({int downloaded, int total})?>, int>(
      (ref, artistId) => _countsOf(ref.watch(_artistCountsProvider(artistId))),
    );

/// Whether [LibraryScope] can play/queue now and what its download actions
/// offer: the one enablement predicate of a scope; that of a whole list is
/// [canPlayListProvider].
///
/// Album/artist scopes read the counts that their cards show. Unknown is not
/// zero: while they load, or when the library has no track of the scope, the
/// result is `unknown`.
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
          counts = ref.watch(_albumCountsProvider(albumId)).value;
        case ArtistScope(:final artistId):
          counts = ref.watch(_artistCountsProvider(artistId)).value;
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
