import 'dart:async';

import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/models/server_file.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/repositories/sync_cursor_store.dart';
import 'package:frontend/services/download_providers.dart'
    show localCoverArtStoreProvider;
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/edit_sync_mutex.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/storage/owned_file_cleanup_providers.dart';
import 'package:frontend/services/sync_service.dart';
import 'package:riverpod/riverpod.dart';

class TrackSyncState {
  final bool isSyncing;
  final String? error;

  /// That a library (catalog) sync runs, or how the last one ended:
  /// [NoSyncLine] after a good one and before the first. A refresh of a single
  /// track publishes only [error].
  final SyncLine library;
  final int queueMutationVersion;
  final int downloadMutationVersion;
  final Set<int> affectedQueueSessionIds;
  final Set<String> deletedTrackUuids;

  /// Sessions of [affectedQueueSessionIds] whose removed current item was
  /// the end of the queue (no wrap): playback there stops.
  final Set<int> endedQueueSessionIds;

  const TrackSyncState({
    this.isSyncing = false,
    this.error,
    this.library = const NoSyncLine(),
    this.queueMutationVersion = 0,
    this.downloadMutationVersion = 0,
    this.affectedQueueSessionIds = const {},
    this.deletedTrackUuids = const {},
    this.endedQueueSessionIds = const {},
  });
}

class TrackSyncNotifier extends AsyncNotifier<TrackSyncState> {
  @override
  Future<TrackSyncState> build() async {
    return const TrackSyncState();
  }

  /// The currently running guarded operation (a [sync] or [refreshTracks]),
  /// so [syncFresh] can wait it out. Set/cleared in lockstep with
  /// `isSyncing`.
  Future<SyncLine?>? _inFlightRun;

  /// What failed the last [syncFreshBetweenBatches] or [refreshTracks]; null
  /// when it went well, did not run or waits for a sign-in or the right server.
  Object? get lastFailure => _lastFailure;
  Object? _lastFailure;

  Future<void> sync() async {
    await _syncOnce();
  }

  /// Like [sync], but guarantees a flush + `/changes` pull that *started
  /// after this call* has completed: if a sync is already in flight (whose
  /// pull may predate the caller's precondition) it is awaited first and
  /// then a fresh one is run. Returns true only when that fresh pull
  /// succeeded; false when offline, when no connection is verified (it
  /// never waits on the binding gate), when the session ended meanwhile, or
  /// when the pull failed (the error is still published on [state]). Used
  /// where a stale local revision would be sent to the server (e.g. the convert
  /// flow's `base_revision`) and after a server-side change the client must
  /// pick up (a finished conversion).
  Future<bool> syncFresh() async =>
      await _syncFresh(sendsBatches: true) is NoSyncLine;

  /// [syncFresh] for the sender of the batches, which goes on by itself: a
  /// failed pull must not start it again.
  Future<bool> syncFreshBetweenBatches() async {
    _lastFailure = null;
    return await _syncFresh(sendsBatches: false) is NoSyncLine;
  }

  /// The server has said, outside a sync, that its file of [uuidId] is [file].
  /// When that is news a sync is started, for what else has changed with the
  /// file; it is not waited for.
  Future<void> storeServerFile(String uuidId, ServerFile file) async {
    final db = ref.read(databaseProvider);
    if (await db.raiseServerFile(uuidId, file) && ref.mounted) {
      unawaited(syncFresh());
    }
  }

  /// How the fresh sync ended; null when none did.
  Future<SyncLine?> _syncFresh({required bool sendsBatches}) async {
    // No verified connection: fail now rather than wait on the gate (or on a
    // run that waits on it) -- this is a user-facing, bounded call.
    if (ref.read(serverBindingGateProvider).state is! BindingVerified) {
      return null;
    }
    // Bounded: each in-flight run we wait out finishes in finite time, and
    // a fresh entrant can't slip in between our null check and
    // `_runGuarded`'s synchronous isSyncing claim (no awaits between them).
    for (var i = 0; i < 5; i++) {
      final inFlight = _inFlightRun;
      if (inFlight != null) {
        await inFlight;
        if (!ref.mounted) return null;
        continue;
      }
      if (ref.read(offlineModeProvider)) return null;
      return _syncOnce(sendsBatches: sendsBatches);
    }
    return null;
  }

  /// A user's own action (Convert) waits out a pending binding verdict, up to
  /// [ServerBindingGate.tokenWaitBound], instead of failing at once.
  /// Background callers use [syncFresh] and keep failing fast.
  ///
  /// How the sync ended, [NoSyncLine] when it went well. Null when no library
  /// sync ended: not verified, offline or signed out.
  Future<SyncLine?> syncFreshForUserAction() async {
    await ref.read(serverBindingGateProvider).verdictSettled();
    return ref.mounted ? _syncFresh(sendsBatches: true) : null;
  }

  Future<SyncLine?> _syncOnce({bool sendsBatches = true}) async {
    // Null while the server's changes were not asked for.
    SyncRun? pull;
    // Flush pending edits, then pull once none is left to send, in the same
    // hold of the mutex: every edit the flush delivered is on the server before
    // the pull reads the track back. An edit still open when the pull writes a
    // track (the flush stopped or skipped it, it is in conflict, or it was made
    // since) stays on top of what the pull writes, and undoing it goes back to
    // that.
    final end = await _runGuarded((service) async {
      final pulled = await ref.read(editOutboxProvider).flushTrackEditsThen(
        service.bindingToken,
        () {
          pull = ref.read(lastSyncsProvider.notifier).start(SyncJob.library);
          return service.syncChanges();
        },
      );
      // Null when the gate moved on mid-flush (e.g. a different-server report):
      // nothing further is sent this pass.
      return pulled ?? const SyncResult();
    }, library: true);
    final isGood = end is NoSyncLine;
    if (isGood) await pull?.endedWell();
    // Finish take-server resolutions deferred while offline or mid-sync —
    // outside the critical section; refreshTracks re-takes the guards itself.
    if (isGood && ref.mounted) {
      await ref.read(editOutboxProvider).retryTakeServerResolutions();
    }
    // Before the batches are sent: a rename may have nothing left to ask.
    if (isGood && ref.mounted) {
      await ref.read(editOutboxProvider).closeMootMergeQuestions();
    }
    // Not awaited: a batch can take minutes.
    if (sendsBatches && ref.mounted) {
      unawaited(ref.read(editOutboxProvider).sendBatches());
    }
    // Nothing went wrong, but the server's changes were not asked for.
    return isGood && pull == null ? null : end;
  }

  /// Reconciles the tracks [uuidIds] to current server truth
  /// ([SyncService.refetchAndApplyTracks]). Used by conflict "take server"
  /// resolution, where the watermark may already have advanced past the
  /// conflicting revision so a `/changes` pull would fetch nothing. Returns
  /// true when they were reconciled; false when skipped (offline, or a sync is
  /// in flight) or the read failed — the caller keeps its resolution marker
  /// and retries after the next sync.
  Future<bool> refreshTracks(
    Set<String> uuidIds, {
    bool rebuildParentFts = true,
  }) async {
    final end = await _runGuarded(
      (service) => ref
          .read(editSyncMutexProvider)
          .run(
            () => service.refetchAndApplyTracks(
              uuidIds,
              rebuildParentFts: rebuildParentFts,
            ),
          ),
    );
    return end is NoSyncLine;
  }

  /// Writes [track], read from the server by a caller that holds the edit
  /// mutex. So it claims no run.
  Future<void> storeTrack(String bindingToken, ClientTrackDto track) =>
      _service(bindingToken).storeTrack(track);

  /// [storeTrack] for all of [tracks] in one write.
  Future<void> storeTracks(String bindingToken, List<ClientTrackDto> tracks) =>
      _service(bindingToken).storeTracks(tracks);

  SyncService _service(String bindingToken) => SyncService(
    db: ref.read(databaseProvider),
    api: ref.read(tracksApiProvider),
    queueRepository: ref.read(queueRepositoryProvider),
    bindingToken: bindingToken,
    ownedFileCleanup: ref.read(ownedFileCleanupProvider),
    removeUnusedCovers: (ids, inUse) =>
        ref.read(localCoverArtStoreProvider).removeEachIfUnused(ids, inUse),
  );

  /// Runs one sync operation with the shared guards: offline no-ops,
  /// `isSyncing` serializes concurrent entrants (two operations publishing
  /// the same mutation version would make the queue player's
  /// `<=`-version guard drop the second one's queue reconciliation), and the
  /// result is mapped onto the state that is current AT PUBLISH TIME. [op]
  /// takes the edit/sync mutex itself for all that it writes to the library.
  /// Returns how [op] ended, [NoSyncLine] when it went well; null when it did
  /// not run, waits for a sign-in or for the right server, or outlived its
  /// session.
  Future<SyncLine?> _runGuarded(
    Future<SyncResult> Function(SyncService service) op, {
    bool library = false,
  }) {
    _lastFailure = null;
    // Offline mode skips entirely — the network call would just fail.
    // OfflineModeNotifier re-invokes sync on recovery, so the next online
    // tick will pick up everything that changed while we were dark.
    if (ref.read(offlineModeProvider)) return Future.value();
    final current = state.value;
    if (current != null && current.isSyncing) return Future.value();
    // `_inFlightRun` is the synchronous claim while `_runGuardedBody` awaits
    // the binding gate (before it publishes isSyncing:true).
    if (_inFlightRun != null) return Future.value();
    final run = _runGuardedBody(op, library: library);
    _inFlightRun = run;
    return run.whenComplete(() {
      if (identical(_inFlightRun, run)) _inFlightRun = null;
    });
  }

  /// [library]: a catalog sync, which owns [TrackSyncState.library]; other
  /// runs carry it over. A 401 is a wait, not a failure: what the state said
  /// before the run is restored.
  Future<SyncLine?> _runGuardedBody(
    Future<SyncResult> Function(SyncService service) op, {
    required bool library,
  }) async {
    // Wait until the binding gate has verified the current connection, and
    // capture its token; every write of this run is
    // fenced by it. A gate closed with the scope (reset/disconnect) skips
    // silently (no state, no error).
    final gate = ref.read(serverBindingGateProvider);
    final String bindingToken;
    final int? connection;
    try {
      bindingToken = await gate.awaitVerified();
      // Same synchronous segment: the connection this token was verified on.
      connection = gate.verifiedConnection;
    } on BindingGateClosedException {
      return null;
    }
    if (ref.read(offlineModeProvider)) return null;

    // No awaits between this check and the isSyncing:true publish below, so
    // two entrants can't both pass the guard ([_runGuarded] also holds the
    // `_inFlightRun` claim across the gate wait above).
    final current = state.value;
    if (current != null && current.isSyncing) return null;

    final before = current?.library ?? const NoSyncLine();
    state = AsyncData(
      TrackSyncState(
        isSyncing: true,
        library: library ? const SyncingLine() : before,
        queueMutationVersion: current?.queueMutationVersion ?? 0,
        downloadMutationVersion: current?.downloadMutationVersion ?? 0,
      ),
    );

    SyncService? service;
    try {
      service = _service(bindingToken);
      final result = await op(service);
      if (!ref.mounted) return null;
      const end = NoSyncLine();
      state = AsyncData(
        _publishedState(
          state.value ?? current,
          result,
          library: library ? end : before,
        ),
      );
      // Retries rows a failed cleanup attempt kept.
      ref.read(ownedFileCleanupRunnerProvider).request('sync');
      return end;
    } catch (e) {
      if (!ref.mounted) return null;
      final latest = state.value ?? current;
      final committed = service?.committedChanges ?? const SyncResult();
      if ((e is ApiException && e.statusCode == 401) ||
          e is ServerInstanceChangedException) {
        // A 401, or a page stamped by another server: a wait, not a
        // failure. Back to the pre-run state; the client's 401 hook
        // already withheld the token and handed the 401's stamp to the gate
        // (signed out, or another server), and a stamp mismatch is handed to
        // the gate (the different-server flow).
        if (e is ServerInstanceChangedException && connection != null) {
          gate.reportDifferentInstance(connection, e);
        }
        state = AsyncData(
          _publishedState(
            latest,
            committed,
            error: current?.error,
            library: before,
          ),
        );
        return null;
      }
      final end = _endOf(e);
      state = AsyncData(
        _publishedState(
          latest,
          e is BindingFencedException ? const SyncResult() : committed,
          error: e.toString(),
          library: library ? end : before,
        ),
      );
      return end;
    }
  }

  /// Keeps [error] as [lastFailure] and says what it means. A refusal without a
  /// sentence is an ordinary failure: the error code is for no person.
  SyncLine _endOf(Object error) {
    _lastFailure = error;
    if (error is ServerRegressedException) return const ServerRestoredLine();
    final refusal = error is ApiException ? error.finalRefusalMessage : null;
    return refusal == null ? const SyncFailedLine() : SyncRefusedLine(refusal);
  }

  /// The one publication of what a run changed (success or failure): bumps
  /// each mutation version once, and only when that kind of change happened.
  TrackSyncState _publishedState(
    TrackSyncState? latest,
    SyncResult changes, {
    String? error,
    required SyncLine library,
  }) {
    final queueVersion = latest?.queueMutationVersion ?? 0;
    final downloadVersion = latest?.downloadMutationVersion ?? 0;
    return TrackSyncState(
      error: error,
      library: library,
      queueMutationVersion: changes.affectedQueueSessionIds.isEmpty
          ? queueVersion
          : queueVersion + 1,
      downloadMutationVersion: changes.deletedTrackUuids.isEmpty
          ? downloadVersion
          : downloadVersion + 1,
      affectedQueueSessionIds: changes.affectedQueueSessionIds,
      deletedTrackUuids: changes.deletedTrackUuids,
      endedQueueSessionIds: changes.endedQueueSessionIds,
    );
  }
}

final trackSyncProvider =
    AsyncNotifierProvider<TrackSyncNotifier, TrackSyncState>(
      TrackSyncNotifier.new,
    );
