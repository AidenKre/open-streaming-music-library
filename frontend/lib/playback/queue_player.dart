import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/models/seekable_length.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_focus.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/download_faults.dart';
import 'package:frontend/playback/loaded_queue.dart';
import 'package:frontend/playback/local_source_policy.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/playback/playback_target_resolver.dart';
import 'package:frontend/playback/queue_order_manager.dart';
import 'package:frontend/playback/queue_window.dart';
import 'package:frontend/playback/saved_queue.dart';
import 'package:frontend/playback/shown_track.dart';
import 'package:frontend/playback/source_failure_classifier.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/session_readiness.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:riverpod/riverpod.dart';

/// The playback core. Invariants:
///  1. It alone writes playback state; each publication is coherent
///     (identity, position and duration belong to the same item).
///  2. Lifecycle ([lifecycle]), desired transport and processing are
///     independent axes (see [PlaybackSlice]).
///  3. The lane serializes command issuance only: engine commands return
///     once issued and loads complete as engine events, so pause, stop and
///     focus loss never wait behind a load.
///  4. Lane code never awaits a public, lane-enqueuing method.
///  5. Audio focus events arrive as commands through the lane
///     ([AudioFocusOwner]); the engine gates audible output on focus.
///     Asked to relinquish ([FocusRelinquisher]) it pauses in the lane and
///     acknowledges outside it once the engine reports not playing; while
///     it has yielded the output, automatic continuations do not play.
///  7. The engine window is one contiguous interval ([QueueWindow]); a
///     distant jump rebases; hydration is applied in the lane only while
///     its session, queue, window and source configuration are current.
///  8. Resolvers and the failure classifier decide; this core publishes
///     their issues ([PlaybackIssueBus]), on success and on rejection.
///  9. Clicks are emitted only by [PlaybackRequests.submit], never here.
///  10. Observers ([NowPlayingPublisher], queue warm, the listen tracker
///     and recorder) never mutate it; listen accounting reads engine
///     observations only.
///  12. Quiesce closes admission synchronously; quiesced is terminal.
///  13. Every listener task has an error sink; recovery is bounded. A typed
///     engine command failure that diverged the engine is rebuilt from
///     queue data, at most 3 times per run.
///  14. Its dependencies are scope-bound providers; a reset rebuilds them.
///  15. Unknown duration is null, never zero.
///
/// State written outside the lane, and its guard:
///  * `_onPlayerStateChanged` (synchronous engine listener):
///    `_engineReportsPlaying`, and on a ready report clears `_endAccepted`
///    and `_queueEnd`, all before the [_reportsIgnored] check; behind it, a
///    newly accepted end sets `_endAccepted` and clears `_queueEnd`, and the
///    transport axes are published.
///  * `_onPositionChanged`, behind [_reportsIgnored]: publishes the
///    position; behind `_admissionClosed` it restarts `_sinceCursorSave` and
///    queues the cursor save on the lane.
///  * `_onObservation`, behind [_reportsIgnored] and `uncertain`:
///    `_lastSettledItemId`, clears `_damageEvidence` once confirmed, may end
///    the failure run, and publishes the measured duration of the current
///    item only.
///  * `_onSourceFailure` (off-lane task): before its awaits, behind the
///    session and `_recoveryExhausted` check, `_attemptedSources` and a drop
///    of `_damageEvidence`; after them, behind the session and `_failureRun`
///    re-check, `_damageEvidence` and `_transientStreamFailure`.
///  * `_rescueStreamFailureOffline` (offline listener): clears
///    `_transientStreamFailure`, no guard.
///  * The command-failure listener: `_engineDiverged`, only for the current
///    seed's revision.
///  * The stream-quality, download-status and binding-gate listeners:
///    `_sourceConfigVersion`, no guard.
///  * [setVolume]: the volume and its preference, written together in one
///    synchronous step after its only await (the preferences), behind
///    `ref.mounted` plus `_admissionClosed` before and after that await.
///  * `_restorePersistedVolume` (the volume) and the session-ready callback
///    (`_lifecycle` none to active): behind `ref.mounted`.
///  * The stream-quality listener hands the new preset to the engine
///    (`setStreamQuality`) outside the lane, no guard.
///  * Off-lane durable writes: the missing-download reconcile and the
///    damage mark ([DownloadFaults]), the suspect set of
///    `LocalSourcePolicy`, the startup prune of inactive sessions, and the
///    deletion of a replaced session.
///  * [admitReplacement], [stop] and [quiesce] advance `_requestRevision`
///    synchronously by design; [quiesce] also closes admission synchronously.
class QueuePlayer extends Notifier<AudioState>
    implements AudioFocusOwner, FocusRelinquisher, FocusReturnListener {
  static const _volumePreferenceKey = 'audioVolume';

  QueuePlayer({this.onTask});

  /// Test seam; empty (null) in the app. Told of every task [_offLaneTask]
  /// starts, with its error-handled future, so a test can wait for that task
  /// to settle. An error it throws goes to the off-lane task's error sink.
  final void Function(String task, Future<void> settled)? onTask;

  /// How soon after the queue's real end an added track still continues
  /// playback: a track added within this window of the end starts it. The
  /// add is measured from its submission (the tap). Later
  /// adds rest paused on the added track at 0:00.
  static const queueEndResumeGrace = Duration(milliseconds: 250);

  late PlaybackEngine _player;
  late QueueRepository _queueRepo;
  late PlaybackTargetResolver _targetResolver;
  late QueueOrderManager _orderManager;
  late SavedQueue _saved;
  late DownloadFaults _downloadFaults;
  late QueueWindow _window;
  late LoadedQueue _loaded;
  late ShownTrackWatch _shownTrack;
  late AudioFocus _focus;

  /// Bumped when stream quality or download states change, so a hydration
  /// proposal built under the old configuration is not applied.
  int _sourceConfigVersion = 0;

  /// Set when an OS interruption paused playing audio; any later transport
  /// command by the user clears it, so their choice is never undone.
  bool _resumeAfterInterruption = false;

  /// Set when handing the output over paused playing audio; any later pause
  /// or play of the library clears it. Read when the output comes back
  /// unused ([onFocusReturned]).
  bool _resumeWhenFocusReturns = false;

  /// How many pause and play commands have run in the lane, and whether the
  /// newest of them asked for play. Written only by [_pauseInLane] and
  /// [_resumeInLane]. An advance the engine reported is carried out later,
  /// in the lane; these tell it whether a pause or play ran in between
  /// ([_advancePlays]).
  int _transportCommands = 0;
  bool _newestCommandPlays = false;

  final List<StreamSubscription<Object?>> _subscriptions = [];
  Future<void> _mutationTail = Future<void>.value();
  bool _stopInProgress = false;

  /// The engine's last reported desired transport.
  bool _engineReportsPlaying = false;

  /// An engine end was accepted and the engine has not reported ready since.
  /// A completed report while armed repeats that end (for example the wrap's
  /// own playlist edit settling) and is dropped; any ready report disarms it.
  bool _endAccepted = false;

  /// The queue's real end, recorded by [_onEngineEnded] when no next item
  /// was found (no wrap). [since] started when the engine reported the end.
  /// The record only counts while [_queueHasEnded] holds. A ready report, a
  /// newly accepted end or a seek back into the track clears it, so only the
  /// end being handled now can set it.
  ({int sessionId, int itemId, MonotonicStopwatch since})? _queueEnd;

  /// Whether the recorded end still stands: same session, same current item,
  /// and the engine still completed. A seek back into the track (ready), a
  /// new queue or a move elsewhere voids it.
  bool get _queueHasEnded {
    final end = _queueEnd;
    return end != null &&
        state.queue.sessionId == end.sessionId &&
        state.queue.currentItemId == end.itemId &&
        state.playback.processing == EngineProcessingState.completed;
  }

  /// The Clears whose tracks [restoreCleared] has put back.
  final Set<ClearedQueue> _restoredClears = {};

  /// Newest admitted replacement request.
  int _requestRevision = 0;
  PlaybackLifecycle _lifecycle = PlaybackLifecycle.none;
  Future<void>? _quiescing;
  late Clock _clock;
  late PlaybackIssueBus _issues;
  late SourceFailureClassifier _classifier;
  late LocalSourcePolicy _localSources;

  /// Monotonic time since the last throttled cursor save.
  MonotonicStopwatch? _sinceCursorSave;

  @override
  AudioState build() {
    _player = ref.read(playbackEngineProvider);
    _queueRepo = ref.read(queueRepositoryProvider);
    _targetResolver = ref.read(playbackTargetResolverProvider);
    _orderManager = ref.read(queueOrderManagerProvider);
    _saved = SavedQueue(_queueRepo, _orderManager);
    _downloadFaults = DownloadFaults(ref);
    _window = ref.read(queueWindowProvider);
    _loaded = LoadedQueue(_queueRepo, _player, _window);
    _watchShownTrack();
    _focus = ref.read(audioFocusProvider);
    _clock = ref.read(clockProvider);
    _issues = ref.read(playbackIssueBusProvider);
    _classifier = ref.read(sourceFailureClassifierProvider);
    _localSources = ref.read(localSourcePolicyProvider);
    _focus.bind(AudioOutput.queue, this);

    // A stream that failed transiently while online
    // is rescued under the offline policy once the app knows it is offline.
    ref.listen<bool>(offlineModeProvider, (previous, offline) {
      if (previous == false && offline) _rescueStreamFailureOffline();
    });

    ref.listen<bool>(streamsUnavailableNowProvider, (_, unavailable) {
      if (!unavailable) _runTask('saved place', _returnToSavedPlace);
    });

    // Push stream quality changes into the player so newly-built sources use
    // the user's current preset. The very first fire happens during build() —
    // before `state` is initialised — so we only push the quality through and
    // skip the rebuild on that initial call.
    ref.listen<String>(streamQualityProvider, (previous, next) {
      _player.setStreamQuality(next);
      if (previous != null) {
        _sourceConfigVersion++;
        final kind = ref.read(streamQualityChangeKindProvider);
        // Through the lane: never interleaved with a structural operation,
        // and at the position (and item) current when it runs.
        if (kind != null) {
          _runTask('quality rebuild', () => _rebuildForQuality(kind, next));
        }
      }
    }, fireImmediately: true);

    // When a track is downloaded or deleted while it's already in the loaded
    // player window, its in-flight just_audio source still points at the old
    // stream/file URI. Refresh metadata and rebuild any source whose local
    // file vs streaming availability changed. Skip the synthetic
    // AsyncLoading → AsyncData(initial) transition that fires once on build —
    // there's no real download-state change to reconcile yet.
    ref.listen<AsyncValue<int>>(downloadStatusVersionProvider, (
      previous,
      next,
    ) {
      final previousValue = previous?.value;
      final nextValue = next.value;
      if (previousValue == null || nextValue == null) return;
      if (previousValue == nextValue) return;
      _sourceConfigVersion++;
      _runTask(
        'download refresh',
        () => _loaded.refreshSources(state.queue.sessionId),
      );
    });

    // The binding gate's verdicts reach the engine's media-token sources in
    // this lane.
    _subscriptions.add(
      ref.read(serverBindingGateProvider).states.listen((gateState) {
        final action = mediaTokenActionFor(gateState);
        if (action == MediaTokenAction.none) return;
        _sourceConfigVersion++;
        _runTask('media token', () => _applyMediaTokenAction(action));
      }),
    );

    ref.listen<AsyncValue<TrackSyncState>>(trackSyncProvider, (previous, next) {
      final previousValue = previous?.value;
      final nextValue = next.value;
      if (nextValue == null) return;
      final previousVersion = previousValue?.queueMutationVersion ?? 0;
      if (nextValue.queueMutationVersion <= previousVersion) return;
      if (nextValue.affectedQueueSessionIds.isEmpty) return;
      _runTask(
        'sync reconcile',
        () => _reconcileInLane(
          nextValue.affectedQueueSessionIds,
          endedSessionIds: nextValue.endedQueueSessionIds,
        ),
      );
    });

    _subscriptions.add(
      _player.transportStateStream.listen(_onPlayerStateChanged),
    );
    _subscriptions.add(_player.positionStream.listen(_onPositionChanged));
    // The measured duration comes only from settled observations of the
    // current item: identity and duration always belong together, and an
    // unknown one is null.
    _subscriptions.add(_player.observations.listen(_onObservation));
    _subscriptions.add(_player.loadEvents.listen(_onLoadEvent));
    _subscriptions.add(
      _player.sourceFailures.listen(
        (failure) => _offLaneTask(
          'source failure',
          () => _onSourceFailure(
            itemId: failure.source?.itemId,
            trackUuid: failure.source?.trackUuid,
            sourcePath: failure.source?.localPath,
            sourceKey: failure.source?.sourceId,
            uncertain: failure.uncertain,
            errorCode: failure.errorCode,
            errorMessage: failure.errorMessage,
          ),
        ),
      ),
    );
    _subscriptions.add(
      _player.currentItemIdStream.listen((currentItemId) {
        _runTask('item change', () => _onCurrentItemChanged(currentItemId));
      }),
    );
    _subscriptions.add(
      _player.commandFailures.listen((failure) {
        _issues.publish(PlaybackEngineCommandFailed(failure));
        if (failure.diverged) {
          // Untrusted from now on, even if the rebuild cannot finish.
          if (failure.seedRevision == _seed?.revision) _engineDiverged = true;
          _runTask(
            'engine rebuild',
            () => _rebuildAfterCommandFailure(failure),
          );
        }
      }),
    );
    _subscriptions.add(
      _player.unavailableAdvanceStream.listen((event) {
        final commandsAtReport = _transportCommands;
        final playingAtReport = state.playback.playWhenReady;
        _runTask(
          'unavailable advance',
          () => _onUnavailableAdvance(event, commandsAtReport, playingAtReport),
        );
      }),
    );

    ref.onDispose(() {
      // The engine and window belong to their providers' scope, which
      // disposes them; a rebuilt player reuses the live ones.
      _focus.release(AudioOutput.queue, this);
      _shownTrack.close();
      for (final sub in _subscriptions) {
        unawaited(sub.cancel());
      }
    });

    unawaited(_activateWhenReady());
    unawaited(
      Future.microtask(
        () => _offLaneTask('startup restore', _restoreStartupState),
      ),
    );
    return const AudioState();
  }

  /// Lifecycle none -> active with the session-ready signal, independent of
  /// the volume restore.
  Future<void> _activateWhenReady() async {
    await ref.read(sessionReadinessProvider).ready;
    if (!ref.mounted || _lifecycle != PlaybackLifecycle.none) return;
    _lifecycle = PlaybackLifecycle.active;
  }

  /// Buffered tracks switch to the new quality: all of them, or for a temporary
  /// change only the current one, which spares the window ahead.
  Future<void> _rebuildForQuality(
    QualityChangeKind kind,
    String quality,
  ) async {
    if (state.queue.sessionId == null || _stopped != null) return;
    if (kind == QualityChangeKind.full) {
      return _player.rebuildAllSources(quality, _player.position);
    }
    // A downloaded file sounds the same at any stream quality: rebuilding it
    // would only interrupt playback.
    final item = _player.currentItemId;
    final kindOfItem = item == null ? null : _player.sourceKindOf(item);
    if (kindOfItem == PlaybackSourceKind.local) return;
    await _player.rebuildCurrentSource(quality, _player.position);
  }

  // ---- request entry points (used by PlaybackRequests) ------------------

  /// Admits a replacement request: its revision is the
  /// newest; any older pending replacement is superseded. Stop and quiesce
  /// also advance it.
  int admitReplacement() => ++_requestRevision;

  /// The newest admitted replacement revision (an Enqueue compares it to
  /// know whether a newer replacement was admitted while it waited).
  int get requestRevision => _requestRevision;

  /// Whether a request admitted at [revision] may still activate.
  bool isCurrentRequest(int revision) =>
      revision == _requestRevision && !_admissionClosed;

  /// Activates a prepared session on the lane: only for the newest
  /// admitted request; the conditional repository activation fails
  /// (stale) for a session that is gone. State is committed last; if the
  /// start fails after activation, the previous session is reactivated. Once
  /// it has started, the previous one is deleted, outside the lane.
  Future<ActivationResult> activatePreparedSession(
    int sessionId,
    PlaybackTarget target, {
    required bool autoPlay,
    required int requestRevision,
    required bool followsShuffle,
  }) async {
    var result = ActivationResult.superseded;
    await _serialize(() async {
      if (requestRevision != _requestRevision) return;
      // The stored one: a saved queue may not be shown yet.
      final previous = (await _queueRepo.getActiveSession())?.id;
      try {
        await _queueRepo.activateSession(sessionId);
      } on PreparedSessionGone {
        // Any other error propagates: the request ends Failed; the activation's
        // transaction changed nothing.
        result = ActivationResult.stale;
        return;
      }
      final engineRevision = _player.playlistRevision;
      final before = state;
      try {
        final current = await _saved.takeModes(
          sessionId,
          target.entry,
          repeat: state.queue.repeatMode,
          shuffle: followsShuffle ? state.shuffle.shuffleOn : null,
        );
        await _startSession(
          sessionId,
          autoPlay: autoPlay,
          overrideCurrentItem: current,
          currentSourceKind: target.sourceKind,
        );
      } catch (_) {
        // The start failed: the prepared session (discarded by the caller)
        // must not stay active, and the current queue, status and audio
        // stay as they were.
        await _saved.reactivate(previous);
        if (_player.playlistRevision != engineRevision) {
          try {
            await _restoreAfterFailedStart(before);
          } catch (_) {
            /* as above */
          }
        }
        rethrow;
      }
      result = ActivationResult.accepted;
      _saved.waitingItemId = null;
      if (previous != null) {
        _offLaneTask('replaced queue', () async {
          await _queueRepo.discardSession(previous);
        });
      }
    });
    return result;
  }

  /// A failed start had already seeded the engine with the prepared
  /// session: give the engine the queue [before] described again, at its
  /// item and position; if that fails too, stop honestly (empty state). A
  /// saved queue that was not shown stays the active one.
  Future<void> _restoreAfterFailedStart(AudioState before) async {
    final sessionId = before.queue.sessionId;
    final itemId = before.queue.currentItemId;
    if (sessionId != null && itemId != null) {
      try {
        await _queueRepo.activateSession(sessionId); // if the first try failed
        final entry = await _queueRepo.getPlaybackEntryForItem(
          sessionId,
          itemId,
        );
        if (entry == null) throw StateError('The current item is gone');
        await _startSession(
          sessionId,
          autoPlay: before.playback.playWhenReady,
          initialPosition: before.playback.position,
          overrideCurrentItem: entry,
          cause: PlaybackTransitionCause.reconcileContinuation,
        );
        return;
      } catch (_) {
        // fall through to a stop
      }
    }
    _stopInProgress = true;
    try {
      _window.reset();
      state = AudioState(
        playback: PlaybackSlice(volume: state.playback.volume),
      );
      await _player.stop();
      if (sessionId != null) await _queueRepo.deactivateAll();
    } finally {
      _stopInProgress = false;
    }
  }

  Future<void> skipNext() => _skip(PlayOrderDirection.forward);

  Future<void> skipPrevious() => _skip(PlayOrderDirection.backward);

  /// Backward restarts the current track once 4 seconds of it have played, and
  /// when there is no entry to go back to.
  Future<void> _skip(PlayOrderDirection direction) {
    return _serialize(() async {
      await _keepShownPlace();
      _resetFailureRun(); // a user move starts a new failure run
      _startRebuildRun();
      final backward = direction == PlayOrderDirection.backward;
      Future<void> stayOnTrack() async {
        if (!backward) return;
        final wantPlay = state.playback.playWhenReady;
        await _seekCurrentInLane(Duration.zero, wantPlay: wantPlay);
      }

      if (backward && state.playback.position.inSeconds > 3) {
        return stayOnTrack();
      }
      final QueueSlice(:sessionId, :currentItemId) = state.queue;
      if (sessionId == null || currentItemId == null) return stayOnTrack();

      if (state.queue.repeatMode == QueueRepeatMode.one) {
        await _seekCurrentInLane(Duration.zero, wantPlay: true);
        await _player.play();
        return;
      }

      final target = await _resolveAdvanceTarget(
        sessionId: sessionId,
        direction: direction,
      );
      if (target == null) return stayOnTrack();
      await _playEntry(sessionId, target.entry, target.sourceKind);
    });
  }

  Future<void> skipToTrack(int itemId) {
    return _serialize(() async {
      await _keepShownPlace();
      _resetFailureRun(); // a user move starts a new failure run
      _startRebuildRun();
      final sessionId = state.queue.sessionId;
      if (sessionId == null) return;

      var entry = await _queueRepo.getPlaybackEntryForItem(sessionId, itemId);
      if (entry == null) return;

      // The resolver lands the tap with its kind: online the tapped entry;
      // offline, if its file is no longer on disk, the nearest locally
      // playable entry (forward, then backward).
      final resolution = await _publishIssuesOf(
        await _targetResolver.resolveStart(
          sessionId: sessionId,
          preferredItemId: entry.itemId,
          totalCount: state.queue.totalCount,
          offline: _isOffline,
        ),
      );
      final landing = resolution.target;
      if (landing == null && _isOffline) return;
      if (landing != null) entry = landing.entry;

      await _playEntry(sessionId, entry, landing?.sourceKind);
    });
  }

  Future<void> _playEntry(
    int sessionId,
    QueuePlaybackEntry entry,
    PlaybackSourceKind? sourceKind,
  ) async {
    // An untrusted engine is reseeded onto the item: no seek on it.
    final reseeding = _engineDiverged;
    await _ensureItemLoaded(sessionId, entry, sourceKind: sourceKind);
    if (!reseeding) await _player.seekToItem(entry.itemId);
    await _player.play();
    // The next press counts from here, not from the engine's later report.
    await _onCurrentItemChanged(entry.itemId);
  }

  Future<void> toggleShuffle() => _serialize(_toggleShuffleInternal);

  Future<void> cycleQueueRepeatMode() {
    return _serialize(() async {
      final nextMode = switch (state.queue.repeatMode) {
        QueueRepeatMode.off => QueueRepeatMode.all,
        QueueRepeatMode.all => QueueRepeatMode.one,
        QueueRepeatMode.one => QueueRepeatMode.off,
      };

      await _syncLoopModeForCurrent(mode: nextMode);

      final sessionId = state.queue.sessionId;
      if (sessionId != null) {
        await _queueRepo.updateRepeatMode(sessionId, nextMode.name);
      }

      state = state.copyWith(queue: state.queue.copyWith(repeatMode: nextMode));
    });
  }

  /// Conditional enqueue: applies only to [expectedSessionId], the shown queue
  /// or the saved one that is not shown yet (an enqueue for a session replaced
  /// meanwhile is superseded).
  /// [sinceSubmitted] started at the add's submission (the tap); by default
  /// when this is called.
  Future<EnqueueResult> enqueue(
    List<String> uuids,
    EnqueuePosition position, {
    required int expectedSessionId,
    MonotonicStopwatch? sinceSubmitted,
  }) async {
    final submitted = sinceSubmitted ?? _clock.stopwatch();
    EnqueueResult result = const EnqueueSuperseded();
    await _serialize(() async {
      final QueueSlice(:sessionId, :currentItemId) = state.queue;
      if (uuids.isEmpty) return;
      if (sessionId == null) {
        result = await _enqueueToSaved(expectedSessionId, uuids, position);
        return;
      }
      if (sessionId != expectedSessionId || currentItemId == null) return;
      if (position == EnqueuePosition.end) {
        final snapshot = await _queueRepo.getSessionSnapshot(sessionId);
        if (snapshot == null || snapshot.totalCount == 0) return;
      }
      // Decided before the edit: the edit and engine events may change the
      // processing state.
      final end = _queueHasEnded ? _queueEnd : null;
      // After the end, the first added track becomes current at
      // 0:00; it plays only when added (tapped) at most the grace after
      // the end, else it rests paused.
      Future<void> moveOn(Duration sinceEnd) async {
        final play = sinceEnd <= queueEndResumeGrace;
        if (await _advanceFromCurrent(sessionId, play: play)) _queueEnd = null;
      }

      final added = await _applyQueueEdit(
        sessionId,
        (playingItemId) => _saved.store(
          sessionId,
          uuids,
          position,
          playingItemId: playingItemId,
        ),
        moveOn: end == null
            ? null
            : () => moveOn(end.since.elapsed - submitted.elapsed),
      );
      result = EnqueueApplied(
        addition: end == null ? added?.description : null,
      );
    });
    return result;
  }

  /// Adds to the saved queue [sessionId], which is not shown yet, and shows it
  /// paused if it can play now (at start-up the restore still does that).
  Future<EnqueueResult> _enqueueToSaved(
    int sessionId,
    List<String> uuids,
    EnqueuePosition position,
  ) async {
    final added = await _saved.add(sessionId, uuids, position);
    if (added == null) return const EnqueueSuperseded();
    try {
      if (_lifecycle == PlaybackLifecycle.active) await _showSavedQueue();
    } catch (error, stack) {
      _reportTaskFailure('saved queue', error, stack);
    }
    final shown = added.itemIds.contains(state.queue.currentItemId);
    return EnqueueApplied(addition: shown ? null : added.description);
  }

  /// The playing entry. The engine's own first: it can be one entry further
  /// than the state.
  int? get _currentItemId => _player.currentItemId ?? state.queue.currentItemId;

  /// Adds entries with [add] ([QueueOrderManager.addEntries]) and returns what
  /// it gives. The engine and state follow only after the commit, then
  /// [moveOn] leaves the end of the queue.
  Future<T?> _applyQueueEdit<T extends Object>(
    int sessionId,
    Future<T?> Function(int playingItemId) add, {
    Future<void> Function()? moveOn,
  }) async {
    final added = await _orderManager.addEntries(
      sessionId,
      add,
      playingItemId: () => _currentItemId!,
      isShuffleOn: state.shuffle.shuffleOn,
    );
    if (added == null) return null;
    await _followStoredEdit(
      sessionId,
      () async {
        await _loadStoredFuture(sessionId);
        await moveOn?.call();
      },
      again: () async {
        await _loadStoredFuture(sessionId);
        // A seek or a move, also one of the first try, has left the end.
        if (_queueEnd?.itemId != state.queue.currentItemId) return;
        await moveOn?.call();
      },
    );
    return added;
  }

  /// The steps to run after a stored queue edit whose own steps failed.
  ({int sessionId, Future<void> Function() run})? _unfinishedEdit;

  /// Runs [follow], the steps after a queue edit was stored. Their failure is
  /// a [PlaybackTaskFailed] and not the edit's, which a second try would store
  /// twice. The lists then read the stored queue again, and [again] runs until
  /// the engine holds it: at once, then as each entry begins to play.
  Future<void> _followStoredEdit(
    int sessionId,
    Future<void> Function() follow, {
    required Future<void> Function() again,
  }) async {
    try {
      await follow();
    } catch (error, stack) {
      _reportTaskFailure('queue edit', error, stack);
      _invalidateQueueTracks();
      _unfinishedEdit = (sessionId: sessionId, run: again);
      _runTask('queue edit', _finishStoredEdit);
    }
  }

  Future<void> _finishStoredEdit() async {
    final unfinished = _unfinishedEdit;
    if (unfinished == null) return;
    if (unfinished.sessionId == state.queue.sessionId) await unfinished.run();
    _unfinishedEdit = null;
  }

  /// Makes what the engine holds ahead of the playing entry that of the store,
  /// and publishes it.
  Future<void> _loadStoredFuture(int sessionId) async {
    await _loaded.refreshMetadata(sessionId);
    final playing = await _engineCurrentEntry(sessionId);
    if (playing != null) await _loaded.replaceFuture(sessionId, playing);
    await _publishQueueEdit(sessionId);
  }

  /// Publishes a queue edit that the store and the engine hold already.
  Future<void> _publishQueueEdit(int sessionId) async {
    final shownBefore = state.queue.currentItemId;
    await _refreshCurrentQueueState(sessionId);
    // After the total is current: the edit may grow the queue past the window.
    await _syncLoopModeForCurrent();
    _invalidateQueueTracks();
    _scheduleForwardHydration();
    if (state.queue.currentItemId != shownBefore) {
      await _persistPlaybackCursor();
    }
  }

  /// Takes the entries of [receipt] that are still ahead of the playing one
  /// out of the queue; nothing when another queue has replaced the receipt's.
  /// Throws, with the queue as it was, when the change cannot be stored.
  Future<void> undoPlayNext(PlayNextReceipt receipt) {
    return _serialize(() async {
      if (state.queue.sessionId != receipt.sessionId) return;
      await _removeAhead(receipt.sessionId, receipt.itemIds);
    });
  }

  /// Takes the entries added by hand that are still ahead of the playing one
  /// out of the queue and returns them; null when there are none. Throws, with
  /// the queue as it was, when the change cannot be stored.
  Future<ClearedQueue?> clearManual() async {
    ClearedQueue? cleared;
    await _serialize(() async {
      final sessionId = state.queue.sessionId;
      if (sessionId == null) return;
      final removed = await _removeAhead(
        sessionId,
        await _queueRepo.getQueueTypeItemIds(sessionId, QueueItemTypes.manual),
      );
      if (removed.isEmpty) return;
      cleared = ClearedQueue(
        sessionId: sessionId,
        entries: [for (final e in removed) (itemId: e.itemId, uuid: e.uuidId)],
      );
    });
    return cleared;
  }

  /// Puts the tracks of [cleared] that are still in the library back, behind
  /// the others added by hand. Never starts or moves playback, also when the
  /// queue has ended. Does nothing when another queue has replaced theirs, and
  /// nothing the second time. Throws, with the queue as it was, when the change
  /// cannot be stored.
  Future<void> restoreCleared(ClearedQueue cleared) {
    return _serialize(() async {
      final ClearedQueue(:sessionId, :entries) = cleared;
      if (state.queue.sessionId != sessionId) return;
      if (_restoredClears.contains(cleared)) return;
      final restored = await _applyQueueEdit(sessionId, (_) async {
        final uuids = [for (final entry in entries) entry.uuid];
        final known = await _queueRepo.getLocalSourcesForUuids(uuids);
        uuids.retainWhere(known.containsKey);
        if (uuids.isEmpty) return null;
        return _queueRepo.appendManualItems(sessionId, uuids);
      });
      if (restored != null) _restoredClears.add(cleared);
    });
  }

  /// [QueueOrderManager.removeAhead] of the playing entry; the engine and
  /// state follow.
  Future<List<QueuePlaybackEntry>> _removeAhead(
    int sessionId,
    List<int> itemIds,
  ) async {
    final removed = await _orderManager.removeAhead(
      sessionId,
      itemIds,
      playingItemId: () => _currentItemId!,
    );
    if (removed.isNotEmpty) {
      await _followRemoval(sessionId, removed);
    }
    return removed;
  }

  /// Takes the entry [itemId] out of the queue, unless it is the playing one.
  Future<void> removeFromQueue(int itemId) {
    return _serialize(() async {
      final QueueSlice(:sessionId, :currentItemId) = state.queue;
      if (sessionId == null || currentItemId == null) return;
      final removed = await _orderManager.removeUnlessPlaying(
        sessionId,
        itemId,
        playingItemId: () => _currentItemId!,
      );
      if (removed == null) return;
      await _followRemoval(sessionId, [removed]);
    });
  }

  /// Takes [removed], in play order and gone from the store, out of the
  /// engine and the window, and publishes the edit.
  Future<void> _followRemoval(
    int sessionId,
    List<QueuePlaybackEntry> removed,
  ) => _followStoredEdit(sessionId, () async {
    await _loaded.remove(sessionId, removed);
    await _publishQueueEdit(sessionId);
    if (removed.any((entry) => entry.itemId == _saved.waitingItemId)) {
      await _keepShownPlace();
    }
  }, again: () => _loadStoredFuture(sessionId));

  /// Play/pause toggle, decided here when the command executes (inside the
  /// serial lane), never by a view or the OS: two quick taps alternate, and
  /// the OS media button and in-app buttons can't disagree. It acts
  /// on the desired-transport axis -- what the play/pause control and the
  /// OS state show -- so a tap while loading with play desired pauses.
  Future<void> togglePlayPause() {
    return _serialize(() async {
      if (state.queue.sessionId == null) return;
      await _keepShownPlace();
      _startRebuildRun();
      if (state.playback.playWhenReady) {
        await _pauseInLane();
      } else {
        await _resumeInLane(user: true);
      }
    });
  }

  Future<void> resume() {
    return _serialize(() async {
      if (state.queue.sessionId == null) return;
      await _keepShownPlace();
      _startRebuildRun();
      await _resumeInLane(user: true);
    });
  }

  Future<void> pause() => _serialize(() async {
    await _keepShownPlace();
    await _pauseInLane();
  });

  /// OS interruption began: pause playing audio and
  /// remember to resume it when the interruption ends.
  @override
  void onInterruptionBegan() {
    _runTask('interruption', () async {
      // Whatever a hand-over paused stays paused once this was heard.
      _resumeWhenFocusReturns = false;
      if (!state.playback.playWhenReady) return;
      await _pauseInLane();
      _resumeAfterInterruption = true;
    });
  }

  @override
  void onInterruptionEnded({required bool shouldResume}) {
    _runTask('interruption end', () async {
      final resume = _resumeAfterInterruption && shouldResume;
      _resumeAfterInterruption = false;
      if (resume && state.queue.sessionId != null) await _resumeInLane();
    });
  }

  /// Headphones unplugged: pause, like a user pause.
  @override
  void onBecameNoisy() {
    _runTask('noisy output', () async {
      if (state.playback.playWhenReady) await _pauseInLane();
      _resumeAfterInterruption = false;
      _resumeWhenFocusReturns = false;
    });
  }

  // Lane bodies (invariant: lane code never awaits a public lane method).
  /// [user] marks an explicit user resume: it plays even while preview holds
  /// the output (the engine's `beforePlay` takes it back). Automatic callers
  /// leave it false and keep the yield guard.
  Future<void> _resumeInLane({bool user = false}) async {
    _resumeAfterInterruption = false;
    _resumeWhenFocusReturns = false;
    _transportCommands++;
    _newestCommandPlays = true;
    // A user resume starts a new failure run (a pending check stays valid).
    _resetFailureRun(staleChecks: false);
    if (user && _queueHasEnded) {
      await _seekCurrentInLane(Duration.zero, wantPlay: true);
    }
    _setPlayWhenReady(true);
    final sessionId = state.queue.sessionId;
    final entry = _engineDiverged && sessionId != null
        ? await _engineCurrentEntry(sessionId)
        : null;
    if (entry != null) {
      await _reseedCurrent(
        sessionId!,
        entry,
        _rebuildPosition(entry.itemId, null),
        PlaybackTransitionCause.reconcileContinuation,
        wantPlay: true,
        takeFocus: user,
      );
    } else {
      await _player.play();
    }
    // Mirror of _pauseInLane. A buffering engine corrects it to `loading`
    // with its own state event.
    if (state.playback.status == PlayerStatus.paused) {
      _setPlaybackStatus(PlayerStatus.playing);
    }
  }

  Future<void> _pauseInLane() async {
    _resumeAfterInterruption = false;
    _resumeWhenFocusReturns = false;
    _transportCommands++;
    _newestCommandPlays = false;
    _setPlayWhenReady(false);
    await _player.pause();
    // The paused state is the result of this command: publish it now for
    // the status readers (the OS media session, Last.fm Now Playing); a
    // toggle decides from playWhenReady, set above. The engine's own state
    // event confirms or corrects it later.
    if (state.playback.status == PlayerStatus.playing) {
      _setPlaybackStatus(PlayerStatus.paused);
    }
    await _persistPlaybackCursor();
  }

  /// Pauses in the lane (ordered after admitted work; the engine pause also
  /// cancels a play queued behind a load), then acknowledges outside the
  /// lane once the engine reports not playing.
  @override
  Future<void> relinquishFocus() async {
    if (_lifecycle == PlaybackLifecycle.quiesced) return;
    if (_admissionClosed) {
      final inFlight = _quiescing;
      if (inFlight != null) {
        try {
          await inFlight;
        } catch (_) {}
      }
      return;
    }
    try {
      await _serialize(() async {
        _resumeWhenFocusReturns = false;
        // A transfer refused at the bound leaves the library the holder.
        if (!_focus.yieldedBy(AudioOutput.queue)) return;
        final wasPlaying = state.playback.playWhenReady;
        try {
          await _pauseInLane();
        } finally {
          // Remembered until the next pause or play of the library.
          _resumeWhenFocusReturns = wasPlaying;
        }
      });
    } catch (error, stack) {
      _reportTaskFailure('relinquish', error, stack);
    }
    if (!_engineReportsPlaying) return;
    await _player.transportStateStream.firstWhere(
      (s) => !s.playing,
      orElse: () =>
          const EngineTransportState(false, EngineProcessingState.idle),
    );
  }

  /// The output came back unused (a preview that never sounded was paused
  /// or closed, [AudioFocus.handBack]): what the hand-over paused plays
  /// again, at the same track and position, unless the library was paused,
  /// played or stopped by anything else meanwhile.
  @override
  void onFocusReturned() {
    _runTask('focus returned', () async {
      // Queued behind lane work: the player may be gone by now (a page
      // left while the session scope is torn down).
      if (!ref.mounted) return;
      final resume = _resumeWhenFocusReturns;
      _resumeWhenFocusReturns = false;
      if (resume && state.queue.sessionId != null) await _resumeInLane();
    });
  }

  /// Whether the playback runtime accepts work (the lifecycle axis).
  PlaybackLifecycle get lifecycle => _lifecycle;

  bool get _admissionClosed =>
      _lifecycle == PlaybackLifecycle.stopping ||
      _lifecycle == PlaybackLifecycle.quiesced;

  /// Reset participant: closes admission synchronously (`stopping`),
  /// lets lane work admitted before that settle, stops audio and the OS
  /// media session, then reaches the terminal `quiesced`. No DB writes: the
  /// reset's fence already made durable writes no-ops and the wipe follows.
  /// Idempotent.
  Future<void> quiesce() {
    if (_lifecycle == PlaybackLifecycle.quiesced) return Future.value();
    final inFlight = _quiescing;
    if (inFlight != null) return inFlight;
    _lifecycle = PlaybackLifecycle.stopping;
    _requestRevision++;
    // Chained on the lane directly: _serialize no longer admits anything.
    final future = _mutationTail.then((_) async {
      // Never cleared: quiesced is terminal, so late player events stay
      // ignored.
      _stopInProgress = true;
      try {
        await _player.stop();
        // Nothing plays any more: a coherent empty state (observers, such
        // as the OS now-playing, clear); only the volume is kept.
        state = AudioState(
          playback: PlaybackSlice(volume: state.playback.volume),
        );
      } finally {
        _lifecycle = PlaybackLifecycle.quiesced;
      }
    });
    _mutationTail = future.catchError((_) {});
    return _quiescing = future;
  }

  /// Ends the sound and saves the place; the queue stays, and the next play
  /// goes on from there. It is no choice of a track, so a saved place that
  /// waits for streams stays.
  Future<void> stop() {
    _requestRevision++; // supersedes pending replacement requests
    return _serialize(() async {
      _stopInProgress = true;
      try {
        // Nothing that was to happen by itself still happens.
        _resumeAfterInterruption = false;
        _resumeWhenFocusReturns = false;
        _transportCommands++;
        _newestCommandPlays = false;
        _resetFailureRun();
        _recoveryExhausted = true; // until the next seed
        final ended = _queueHasEnded;
        await _player.stop();
        final itemId = state.queue.currentItemId;
        if (itemId == null) return;
        final blocked = _stoppedForServerBlock;
        final position = blocked?.itemId == itemId
            ? blocked!.position
            : (ended ? Duration.zero : state.playback.position);
        _stoppedForServerBlock = null;
        _stopped = (itemId: itemId, position: position);
        _engineDiverged = true;
        state = state.copyWith(
          playback: state.playback.copyWith(
            status: PlayerStatus.idle,
            playWhenReady: false,
            processing: EngineProcessingState.idle,
            position: position,
          ),
        );
        await _persistPlaybackCursor();
      } finally {
        _stopInProgress = false;
      }
    });
  }

  @visibleForTesting
  Future<void> reconcileAfterSyncQueueMutation(Set<int> affectedSessionIds) =>
      _serialize(() => _reconcileInLane(affectedSessionIds));

  Future<void> _reconcileInLane(
    Set<int> affectedSessionIds, {
    Set<int> endedSessionIds = const {},
  }) async {
    final sessionId = state.queue.sessionId;
    if (sessionId == null || !affectedSessionIds.contains(sessionId)) return;

    final previousCurrentItemId = state.queue.currentItemId;
    final previousPosition = state.playback.position;
    final wasPlaying = state.playback.playWhenReady;
    final snapshot = await _queueRepo.getSessionSnapshot(sessionId);

    if (snapshot == null || snapshot.currentItem == null) {
      _saved.waitingItemId = null;
      await _clearShownQueue();
      return _queueRepo.deactivateAll();
    }

    if (_saved.waitingItemId != null) return _showSavedQueue();

    if (await _playsOnIn(sessionId)) {
      Future<void> follow() async {
        await _loaded.removeDeleted(sessionId);
        await _publishQueueEdit(sessionId);
      }

      return _followStoredEdit(sessionId, follow, again: follow);
    }

    final nextCurrentItem = snapshot.currentItem!;
    final preservePosition = previousCurrentItemId == nextCurrentItem.itemId;
    final endLanding = !preservePosition && endedSessionIds.contains(sessionId);
    final autoPlay = wasPlaying && !endLanding;
    // An end landing rests paused, so neither an interruption's
    // end nor an unused output coming back resumes it.
    if (endLanding) {
      _resumeAfterInterruption = false;
      _resumeWhenFocusReturns = false;
    }
    await _startSession(
      sessionId,
      autoPlay: autoPlay,
      pauseBeforeSeed: wasPlaying && !autoPlay,
      initialPosition: preservePosition ? previousPosition : Duration.zero,
      overrideCurrentItem: nextCurrentItem,
      currentSourceKind: preservePosition
          ? _player.sourceKindOf(nextCurrentItem.itemId)
          : null,
      // Only a reconcile that keeps the current item continues it.
      cause: preservePosition
          ? PlaybackTransitionCause.reconcileContinuation
          : PlaybackTransitionCause.queueReplacement,
    );
    await _persistPlaybackCursor(resetPosition: !preservePosition);
  }

  /// Whether the engine's current entry is still queued and can go on. A
  /// stopped engine can too: it is seeded at the next play.
  Future<bool> _playsOnIn(int sessionId) async =>
      (!_engineDiverged || _stopped != null) &&
      await _engineCurrentEntry(sessionId) != null;

  /// Goes to [requested], or the nearer end of the track. A seek made for the
  /// queue entry [onItemId] is dropped once another one plays.
  Future<void> seek(Duration requested, {int? onItemId}) =>
      _serialize(() async {
        if (onItemId != null && onItemId != _currentItemId) return;
        await _keepShownPlace();
        final position = positionWithin(requested, state.playback.duration);
        _startRebuildRun();
        await _seekCurrentInLane(
          position,
          wantPlay: state.playback.playWhenReady,
        );
        _sinceCursorSave = _clock.stopwatch();
        await _persistPlaybackCursor();
      });

  /// Applies, shows and saves a volume change as one step, so a close (Log
  /// out, a reset, a disposed scope) never leaves the engine at a volume the
  /// saved preference does not have, unless the save itself fails: Log out
  /// wipes nothing, and the next sign-in starts at the saved volume.
  ///
  /// The only wait before the step is for the preferences. A close during
  /// it drops the change whole: not applied, not shown, not saved. After it
  /// the engine call, the state and the save are all issued with no wait in
  /// between, and nothing touches the player or the preferences afterwards.
  /// The save reaches the preferences as it is issued, so a reset's wipe,
  /// which runs after the reset's close, still removes it: nothing is
  /// written back after a wipe.
  Future<void> setVolume(double volume) async {
    if (_admissionClosed || !ref.mounted) return;
    final prefs = await ref.read(sharedPreferencesProvider.future);
    if (!ref.mounted || _admissionClosed) return;
    final applied = _player.setVolume(volume);
    state = state.copyWith(playback: state.playback.copyWith(volume: volume));
    final saved = prefs.setDouble(_volumePreferenceKey, volume);
    await Future.wait([applied, saved]);
  }

  Future<void> _restoreStartupState() async {
    if (!ref.mounted) return;
    await _restorePersistedVolume();
    if (!ref.mounted) return;
    // Restore (and its queue warm and remote source loads) waits for the
    // session with its offline state known (the session-ready signal).
    await ref.read(sessionReadinessProvider).ready;
    if (!ref.mounted) return;
    await _restoreSession();
  }

  Future<void> _restorePersistedVolume() async {
    final prefs = await ref.read(sharedPreferencesProvider.future);
    if (!ref.mounted) return;
    final savedVolume = prefs.getDouble(_volumePreferenceKey);
    if (savedVolume == null) {
      return;
    }

    await _player.setVolume(savedVolume);
    if (!ref.mounted) return;
    state = state.copyWith(
      playback: state.playback.copyWith(volume: savedVolume),
    );
  }

  Future<void> _restoreSession() async {
    if (_hasHydratedSessionState) {
      return;
    }

    // Prepared sessions of a previous run (a request that never activated)
    // and replaced queues are dropped before restoring. The prune
    // never fails: on any error it skips itself, and the restore goes on.
    await _queueRepo.pruneInactiveSessionsOnce();
    // Looked up outside the lane first: a Play meanwhile does not wait for it.
    if (!ref.mounted || await _saved.read() == null) return;
    await _serialize(() async {
      if (!ref.mounted || _hasHydratedSessionState) return;
      await _showSavedQueue();
    });
  }

  Future<void> _clearShownQueue() async {
    await _player.stop();
    _window.reset();
    state = AudioState(
      playback: PlaybackSlice(volume: state.playback.volume),
      queue: QueueSlice(
        repeatMode: state.queue.repeatMode,
        queueVersion: state.queue.queueVersion + 1,
      ),
      shuffle: state.shuffle,
    );
  }

  /// Shows the saved queue, paused, at its place. While streams cannot be
  /// played it lands on the nearest entry that plays from a file, at its
  /// start, or on none; the saved place then waits for streams.
  Future<void> _showSavedQueue() async {
    final saved = await _saved.read();
    if (saved == null || !ref.mounted) return;
    final savedItem = saved.currentItem!;
    final offline = _isOffline;
    final resolution = await _publishIssuesOf(
      await _targetResolver.resolveStart(
        sessionId: saved.session.id,
        preferredItemId: savedItem.itemId,
        totalCount: saved.totalCount,
        offline: offline,
      ),
    );
    final target = resolution.target;
    // Online the saved entry is started even without a target (kind unknown).
    final reached = !offline || target?.entry.itemId == savedItem.itemId;
    if (!reached) _saved.waitingItemId = savedItem.itemId;
    if (!reached && target == null) {
      if (state.queue.sessionId != null) await _clearShownQueue();
      return;
    }
    await _startSession(
      saved.session.id,
      autoPlay: false,
      initialPosition: reached
          ? Duration(milliseconds: saved.session.currentPositionMs)
          : Duration.zero,
      overrideCurrentItem: reached ? null : target!.entry,
      currentSourceKind: target?.sourceKind,
    );
    if (reached) _saved.waitingItemId = null;
  }

  /// Streams can be played again: what waited for them is shown.
  Future<void> _returnToSavedPlace() async {
    if (!ref.mounted || _saved.waitingItemId == null || _isOffline) return;
    await _showSavedQueue();
  }

  /// A press chose the shown entry: a saved place that waits for streams is
  /// given up for it.
  Future<void> _keepShownPlace() async {
    if (_saved.waitingItemId == null || state.queue.sessionId == null) return;
    _saved.waitingItemId = null;
    await _persistPlaybackCursor();
  }

  /// [pauseBeforeSeed]: an end landing stops: a seed without autoplay keeps
  /// a play the engine already issued. Paused only after the
  /// reads, so a failed read leaves the engine as it was.
  Future<void> _startSession(
    int sessionId, {
    required bool autoPlay,
    bool pauseBeforeSeed = false,
    Duration initialPosition = Duration.zero,
    QueuePlaybackEntry? overrideCurrentItem,
    PlaybackTransitionCause cause = PlaybackTransitionCause.queueReplacement,
    PlaybackSourceKind? currentSourceKind,
  }) async {
    final snapshot = await _queueRepo.getSessionSnapshot(sessionId);
    final currentItem = overrideCurrentItem ?? snapshot?.currentItem;
    if (snapshot == null || currentItem == null || snapshot.totalCount == 0) {
      throw StateError('Cannot start an empty queue session');
    }

    final seedEntries = await _window.seedEntriesForPlayPosition(
      sessionId,
      currentItem.playPosition,
    );
    if (seedEntries.isEmpty) {
      throw StateError('Failed to seed the player queue');
    }
    // Read everything before touching the engine (commit last): a failed
    // read leaves engine, window and state as they were.
    final currentTrack = await _queueRepo.getTrackForItem(
      sessionId,
      currentItem.itemId,
    );
    if (currentTrack == null) {
      throw StateError('Current queue item could not be loaded');
    }

    if (pauseBeforeSeed) await _player.pause();
    _resetFailureRun();
    _startRebuildRun();
    await _player.setSeed(
      seedEntries,
      currentItemId: currentItem.itemId,
      sessionId: sessionId,
      cause: cause,
      initialPosition: initialPosition,
      autoPlay: autoPlay,
      shuffleEnabled: snapshot.session.shuffleEnabled,
      currentSourceKind: currentSourceKind,
    );
    _engineSeeded(currentItem.itemId, currentTrack.track.uuidId);

    _window.replaceWindow(
      start: seedEntries.map((entry) => entry.playPosition).reduce(min),
      end: seedEntries.map((entry) => entry.playPosition).reduce(max) + 1,
    );
    final repeatMode = QueueRepeatMode.stored(snapshot.session.repeatMode);
    await _player.setLoopMode(
      _window.loopModeFor(repeatMode, snapshot.totalCount),
    );

    final shown = state.showing(currentTrack, position: initialPosition);
    state = shown.copyWith(
      playback: shown.playback.copyWith(
        status: autoPlay ? PlayerStatus.playing : PlayerStatus.paused,
        playWhenReady: autoPlay,
      ),
      queue: shown.queue.copyWith(
        sessionId: sessionId,
        totalCount: snapshot.totalCount,
        repeatMode: repeatMode,
        queueVersion: state.queue.queueVersion + 1,
      ),
      shuffle: ShuffleSlice(shuffleOn: snapshot.session.shuffleEnabled),
    );
    _scheduleForwardHydration();
  }

  /// Offline, or the server check failed: a stream is then handled like a
  /// non-downloaded item offline.
  bool get _isOffline => ref.read(streamsUnavailableProvider)();

  Future<void> _applyMediaTokenAction(MediaTokenAction action) async {
    final Object player = _player;
    if (player is! MediaTokenSources) return;
    switch (action) {
      case MediaTokenAction.none:
        return;
      case MediaTokenAction.refresh:
        final stopped = _stoppedForServerBlock;
        _stoppedForServerBlock = null;
        final sessionId = state.queue.sessionId;
        final entry =
            stopped != null &&
                sessionId == stopped.sessionId &&
                state.queue.currentItemId == stopped.itemId
            ? await _queueRepo.getPlaybackEntryForItem(
                stopped.sessionId,
                stopped.itemId,
              )
            : null;
        if (entry == null) {
          await player.refreshWithheldMediaTokens();
          return;
        }
        // The stopped track is loaded again where it stood, without playing,
        // the way a start-up restore loads a track at a place: a new seed at
        // the remembered position. The seed builds every source with the
        // token the gate now allows, so no refresh is needed as well.
        await _reseedCurrent(
          sessionId!,
          entry,
          stopped!.position,
          PlaybackTransitionCause.reconcileContinuation,
          wantPlay: false,
        );
        state = state.copyWith(
          playback: state.playback.copyWith(position: stopped.position),
        );
        await _persistPlaybackCursor();
      case MediaTokenAction.releaseAhead:
        await player.releaseRemoteSources(includeCurrent: false);
      case MediaTokenAction.releaseAll:
        final currentItemId = state.queue.currentItemId;
        if (currentItemId != null &&
            _stopped == null &&
            _player.sourceKindOf(currentItemId) == PlaybackSourceKind.remote) {
          // The stop loses the engine's position: remember where the track
          // stood, for when the bound server is back. A second verdict finds
          // the engine already stopped at 0: the place remembered at the
          // first stop of this track is kept.
          final sessionId = state.queue.sessionId;
          final remembered = _stoppedForServerBlock;
          if (sessionId != null &&
              (remembered == null ||
                  remembered.sessionId != sessionId ||
                  remembered.itemId != currentItemId)) {
            _stoppedForServerBlock = (
              sessionId: sessionId,
              itemId: currentItemId,
              position: _player.position,
            );
          }
          await _player.stop();
        }
        await player.releaseRemoteSources(includeCurrent: true);
    }
  }

  /// The core is the applier: it publishes what the resolver found, on
  /// success and on rejection.
  Future<PlaybackTargetResolution> _publishIssuesOf(
    PlaybackTargetResolution resolution,
  ) async {
    await reportIssues(resolution.issues);
    return resolution;
  }

  /// Publishes [issues] as their applier, all before the first repair, so that
  /// listeners hear of them together however long the repairs take. A missing
  /// download confirmed by a file check (resolver or playback) also stops
  /// being claimed by the catalog, so no later seed, rebuild or tap
  /// hands the engine the dead path again.
  ///
  /// With [publish] false (a request superseded while resolving: its issues
  /// are not reported) a confirmed missing download is still reconciled: it
  /// is a fact about the catalog, not about the request.
  Future<void> reportIssues(
    Iterable<PlaybackIssue> issues, {
    bool publish = true,
  }) async {
    if (publish) issues.forEach(_issues.publish);
    for (final issue in issues.whereType<LocalFileMissing>()) {
      await _downloadFaults.missing(issue.trackUuid);
    }
  }

  /// Picks the next entry the player should land on for skipNext / skipPrev /
  /// natural advance. Offline searches the FULL queue (not just the loaded
  /// window) for the nearest entry with a verified local file in [direction];
  /// online uses the immediate next/previous play position. Honours the
  /// current repeat mode for wrapping.
  Future<PlaybackTarget?> _resolveAdvanceTarget({
    required int sessionId,
    required PlayOrderDirection direction,
  }) async {
    return (await _resolveAdvance(
      sessionId: sessionId,
      fromItemId: state.queue.currentItemId,
      lastPlace: state.queue.currentPlayPosition,
      direction: direction,
      offline: _isOffline,
    )).target;
  }

  /// Resolves the landing with the current repeat mode, and publishes the
  /// resolution's issues. The order is played as stored, from the place that
  /// [fromItemId] has there now: a sync can have moved it before the player
  /// hears of that. [lastPlace] stands in for an entry that is gone.
  Future<PlaybackTargetResolution> _resolveAdvance({
    required int sessionId,
    required int? fromItemId,
    required int lastPlace,
    required PlayOrderDirection direction,
    required bool offline,
  }) async {
    final from = fromItemId == null
        ? null
        : await _queueRepo.getPlaybackEntryForItem(sessionId, fromItemId);
    final stored = await _queueRepo.getSessionSnapshot(sessionId);
    return _publishIssuesOf(
      await _targetResolver.resolveAdvance(
        sessionId: sessionId,
        fromPlayPosition: from?.playPosition ?? lastPlace,
        direction: direction,
        repeatMode: state.queue.repeatMode.name,
        totalCount: stored?.totalCount ?? 0,
        offline: offline,
      ),
    );
  }

  /// [commandsAtReport] is [_transportCommands] and [playingAtReport] the
  /// published desired play, both read when the engine reported the move.
  Future<void> _onUnavailableAdvance(
    UnavailableAdvance event,
    int commandsAtReport,
    bool playingAtReport,
  ) async {
    if (_reportsIgnored) return;
    final sessionId = state.queue.sessionId;
    if (sessionId == null) return;
    // The engine reports the item it moved onto without committing it: a
    // natural advance lands on the next position (wrapping at the end), a
    // refresh rescue concerns the current item. Anything else queued behind
    // a move elsewhere and is stale.
    final current = state.queue.currentPlayPosition;
    final atEnd = current + 1 >= state.queue.totalCount;
    final next = !atEnd
        ? current + 1
        : (state.queue.repeatMode == QueueRepeatMode.all ? 0 : -1);
    if (event.itemId != state.queue.currentItemId &&
        event.playPosition != next) {
      return;
    }
    // A rescue of the current item (its download went away) while paused
    // lands paused, like [_skipFailedItem]. Read
    // before the awaits below: engine reports arrive between them. A natural
    // advance plays on when play was desired as the engine reported the
    // move (a pause that ran just before the report holds), unless a pause
    // or play ran in the lane since: then the newest of those decides. The
    // engine's own reports after its move (an end clears its desired play)
    // do not decide.
    final pausedRescue =
        event.itemId == state.queue.currentItemId &&
        !state.playback.playWhenReady;
    final plays = _advancePlays(
      commandsAtReport: commandsAtReport,
      atReport: playingAtReport,
    );

    final resolution = await _resolveAdvance(
      sessionId: sessionId,
      fromItemId: event.itemId,
      lastPlace: event.playPosition,
      direction: PlayOrderDirection.forward,
      offline: true,
    );
    final target = resolution.target;
    if (target == null) {
      await _player.stop();
      return;
    }
    await _ensureItemLoaded(
      sessionId,
      target.entry,
      sourceKind: target.sourceKind,
      cause: PlaybackTransitionCause.naturalAdvance,
    );
    await _player.seekToItem(
      target.entry.itemId,
      cause: PlaybackTransitionCause.naturalAdvance,
    );
    if (_focus.yieldedBy(AudioOutput.queue) || pausedRescue || !plays) return;
    await _player.play();
  }

  bool get _hasHydratedSessionState =>
      state.queue.sessionId != null ||
      _player.queueLength > 0 ||
      state.playback.status != PlayerStatus.idle;

  /// Off: the whole queue returns to its original order (see
  /// [QueueOrderManager.restoreCanonicalOrder]). On: what is ahead of the
  /// current item is shuffled and the rest stays as played.
  Future<void> _toggleShuffleInternal() async {
    final QueueSlice(:sessionId, :currentItemId) = state.queue;
    final enable = !state.shuffle.shuffleOn;
    if (sessionId == null || currentItemId == null) {
      state = state.copyWith(shuffle: ShuffleSlice(shuffleOn: enable));
      return;
    }

    final orderBefore = [
      for (final entry in await _queueRepo.getPlaybackEntries(sessionId))
        entry.itemId,
    ];
    int playingId;
    QueuePlaybackEntry? playing;
    List<QueuePlaybackEntry> entries;
    // The engine can move on until it is rebuilt. Then all of this is done
    // again, or the rebuild would take the new entry out from under it.
    do {
      playingId = await _orderManager.storeShuffle(
        sessionId,
        enable: enable,
        orderBefore: orderBefore,
        playingItemId: () => _currentItemId!,
      );
      playing = await _queueRepo.getPlaybackEntryForItem(sessionId, playingId);
      if (playing == null) return;
      entries = await _window.seedEntriesForPlayPosition(
        sessionId,
        playing.playPosition,
      );
    } while (_currentItemId != playingId);
    await _player.rebuildAroundCurrent(
      currentItemId: playingId,
      entries: entries,
    );
    _window.replaceWindow(
      start: entries.first.playPosition,
      end: entries.last.playPosition + 1,
    );
    await _syncLoopModeForCurrent();
    await _refreshCurrentQueueState(sessionId);
    // Published before the track caches are invalidated.
    state = state.copyWith(shuffle: ShuffleSlice(shuffleOn: enable));
    _invalidateQueueTracks();
    _scheduleForwardHydration();
    if (state.queue.currentItemId != currentItemId) {
      await _persistPlaybackCursor();
    }
  }

  Future<void> _refreshCurrentQueueState(int sessionId) async {
    final currentItemId = _currentItemId;
    if (currentItemId == null) return;

    final currentTrack = await _queueRepo.getTrackForItem(
      sessionId,
      currentItemId,
    );
    if (currentTrack == null) return;
    final snapshot = await _queueRepo.getSessionSnapshot(sessionId);

    final shown = state.refreshed(currentTrack);
    state = shown.copyWith(
      queue: shown.queue.copyWith(totalCount: snapshot?.totalCount),
    );
  }

  /// Makes [entry] loaded. Inside the window it already is (the window is
  /// one contiguous interval); outside it, the window is
  /// rebased around [entry] instead of gaining a distant range, so a
  /// natural advance can never skip positions.
  ///
  /// [sourceKind] is the landing's kind: a loaded item built the other way is
  /// reseeded to apply it. A reseed without a new decision keeps the kind the
  /// engine had applied to the item.
  Future<void> _ensureItemLoaded(
    int sessionId,
    QueuePlaybackEntry entry, {
    PlaybackTransitionCause cause = PlaybackTransitionCause.userSkip,
    bool reseed = false,
    PlaybackSourceKind? sourceKind,
    Duration initialPosition = Duration.zero,
  }) async {
    final applied = _player.sourceKindOf(entry.itemId);
    reseed =
        reseed ||
        _engineDiverged ||
        (sourceKind != null && applied != null && applied != sourceKind);
    if (!reseed && _player.hasItem(entry.itemId)) return;
    final entries = await _window.seedEntriesForPlayPosition(
      sessionId,
      entry.playPosition,
    );
    if (entries.isEmpty) return;
    await _player.setSeed(
      entries,
      currentItemId: entry.itemId,
      sessionId: sessionId,
      cause: cause,
      initialPosition: initialPosition,
      currentSourceKind: sourceKind ?? applied,
    );
    _engineSeeded(entry.itemId, entry.uuidId);
    _window.replaceWindow(
      start: entries.first.playPosition,
      end: entries.last.playPosition + 1,
    );
    await _syncLoopModeForCurrent();
    // A seed commits its current item silently: publish the change here
    // (state, cursor, hydration), as an engine item change would.
    await _onCurrentItemChanged(entry.itemId);
  }

  /// The engine's playlist diverged from what the core asked for (a failed
  /// native command): reseeds from queue data, continuing the same item.
  /// Dropped when a newer seed already replaced the diverged playlist.
  Future<void> _rebuildAfterCommandFailure(EngineCommandFailure failure) async {
    final sessionId = state.queue.sessionId;
    if (_stopInProgress ||
        _stopped != null ||
        sessionId == null ||
        failure.seedRevision != _seed?.revision) {
      return;
    }
    if (++_rebuildsInRun > _maxRebuildsPerRun) {
      // Rebuilding again would loop: stop honestly, keep the queue, and
      // reseed on the next user command.
      _engineDiverged = true;
      await _player.stop();
      _setPlayWhenReady(false);
      developer.log(
        'Rebuild stopped: the engine kept failing after '
        '$_maxRebuildsPerRun rebuilds',
        name: 'QueuePlayer',
      );
      return;
    }
    final entry = await _engineCurrentEntry(sessionId);
    if (entry == null) return;
    final item = entry.itemId;
    final wantPlay = state.playback.playWhenReady;
    final isSeek = failure.command == EngineCommand.seek;
    final position = _rebuildPosition(item, failure);
    final cause =
        isSeek &&
            failure.target?.itemId == item &&
            failure.cause != null &&
            failure.cause != PlaybackTransitionCause.userSeek
        ? failure.cause!
        : PlaybackTransitionCause.reconcileContinuation;
    await _reseedCurrent(sessionId, entry, position, cause, wantPlay: wantPlay);
  }

  /// Seeks the current item; an untrusted engine is reseeded there instead.
  Future<void> _seekCurrentInLane(
    Duration position, {
    required bool wantPlay,
  }) async {
    // The person chose a place: the one remembered at a stop for another
    // server no longer applies.
    _stoppedForServerBlock = null;
    final sessionId = state.queue.sessionId;
    final entry = _engineDiverged && sessionId != null
        ? await _engineCurrentEntry(sessionId)
        : null;
    if (entry != null) {
      await _reseedCurrent(
        sessionId!,
        entry,
        position,
        PlaybackTransitionCause.userSeek,
        wantPlay: wantPlay,
      );
    } else {
      await _player.seek(position);
    }
    // Sent back from its end, the queue has not ended, reported or not.
    final length = state.playback.duration;
    if (length == null || position < length) _queueEnd = null;
    state = state.copyWith(
      playback: state.playback.copyWith(position: position),
    );
  }

  /// Where a reseed of [item] resumes: a failed seek's position for its own
  /// item; where a Stop left it; the engine's when it belongs to [item] (the
  /// last settled one, or nothing settled yet); else the start.
  Duration _rebuildPosition(int item, EngineCommandFailure? failure) {
    if (failure != null &&
        failure.command == EngineCommand.seek &&
        failure.position != null &&
        failure.target?.itemId == item) {
      return failure.position!;
    }
    if (_stopped case final stopped?) {
      return stopped.itemId == item ? stopped.position : Duration.zero;
    }
    return _lastSettledItemId == null || item == _lastSettledItemId
        ? _player.position
        : Duration.zero;
  }

  /// The queue entry of the item the engine was last asked for.
  Future<QueuePlaybackEntry?> _engineCurrentEntry(int sessionId) async {
    final item = _currentItemId;
    return item == null
        ? null
        : _queueRepo.getPlaybackEntryForItem(sessionId, item);
  }

  /// Reseeds [entry] at [position] from queue data, then plays if wanted
  /// and the library still owns the output.
  /// The yield guard on [wantPlay] is for automatic plays, which never take
  /// the output back from preview. A user play sets [takeFocus] and plays
  /// regardless; the engine's `beforePlay` then takes the output back.
  Future<void> _reseedCurrent(
    int sessionId,
    QueuePlaybackEntry entry,
    Duration position,
    PlaybackTransitionCause cause, {
    required bool wantPlay,
    bool takeFocus = false,
  }) async {
    await _ensureItemLoaded(
      sessionId,
      entry,
      cause: cause,
      reseed: true,
      initialPosition: position,
    );
    if (wantPlay && (takeFocus || !_focus.yieldedBy(AudioOutput.queue))) {
      await _player.play();
    }
  }

  /// Applies a forward hydration proposal in the lane, only while it is
  /// still current: same session, queue, window and source configuration
  /// as when it was started. A stale one is dropped and a fresh one
  /// scheduled. Reports whether it was applied.
  Future<bool> _applyHydration(QueueWindowProposal proposal) async {
    try {
      // Issue in the lane; the native application is awaited outside it (a
      // stalled load must never hold the lane).
      Future<bool>? application;
      await _serialize(() async {
        if (_stopped != null) return; // the next seed hydrates again
        if (proposal.context != _hydrationContext() ||
            proposal.windowRevision != _window.windowRevision) {
          _scheduleForwardHydration();
          return;
        }
        if (proposal.entries.isNotEmpty) {
          await _player.addEntries(proposal.entries);
        }
        application = _player.whenApplied();
      });
      if (application == null || !await application!) return false;
      var applied = false;
      await _serialize(() async {
        if (proposal.context != _hydrationContext()) return;
        applied = _window.acknowledge(proposal);
        if (applied) await _syncLoopModeForCurrent();
      });
      return applied;
    } catch (error, stack) {
      _reportTaskFailure('window hydration', error, stack);
      return false;
    }
  }

  /// What a hydration proposal must still match when it is applied.
  ({int? sessionId, int queueVersion, int sourceConfigVersion})
  _hydrationContext() => (
    sessionId: state.queue.sessionId,
    queueVersion: state.queue.queueVersion,
    sourceConfigVersion: _sourceConfigVersion,
  );

  /// The engine loops as the queue committed in [state] asks for.
  Future<void> _syncLoopModeForCurrent({QueueRepeatMode? mode}) {
    final QueueSlice(:sessionId, :totalCount, :repeatMode) = state.queue;
    return _player.setLoopMode(
      _window.loopModeFor(
        mode ?? repeatMode,
        sessionId == null ? null : totalCount,
      ),
    );
  }

  /// The engine finished its playlist. Before the logical end of the
  /// queue (hydration lagged) playback continues with the next item; at
  /// the end, repeat-all wraps to the first playable item. With no next item
  /// the queue has really ended, and that end is recorded ([_queueEnd]) with
  /// [endedSince], started when the engine reported it.
  ///
  /// The next item plays when play was desired as the engine reported the
  /// end ([playingAtReport]), unless a pause or play ran in the lane since
  /// ([commandsAtReport]): then the newest of those decides. The published
  /// desired play cannot tell, because the engine clears its own when it
  /// reports the end.
  Future<void> _onEngineEnded(
    int? endedSession,
    int endedItem,
    MonotonicStopwatch endedSince, {
    required bool playingAtReport,
    required int commandsAtReport,
  }) async {
    final sessionId = state.queue.sessionId;
    if (sessionId == null ||
        _stopped != null ||
        sessionId != endedSession ||
        _player.currentItemId != endedItem) {
      return;
    }
    final play = _advancePlays(
      commandsAtReport: commandsAtReport,
      atReport: playingAtReport,
    );
    // At the logical end the resolver wraps only under repeat-all.
    if (!await _advanceFromCurrent(sessionId, play: play)) {
      _queueEnd = (sessionId: sessionId, itemId: endedItem, since: endedSince);
    }
  }

  /// Moves the engine forward from the current item as a natural advance:
  /// resolves the target (offline aware, issues published), loads it and
  /// seeks to it. Plays only with [play], and not while another output holds
  /// focus. Returns false, changing nothing, when there is no target.
  Future<bool> _advanceFromCurrent(int sessionId, {required bool play}) async {
    final target = await _resolveAdvanceTarget(
      sessionId: sessionId,
      direction: PlayOrderDirection.forward,
    );
    if (target == null) return false;
    await _ensureItemLoaded(
      sessionId,
      target.entry,
      sourceKind: target.sourceKind,
      cause: PlaybackTransitionCause.naturalAdvance,
    );
    await _player.seekToItem(
      target.entry.itemId,
      cause: PlaybackTransitionCause.naturalAdvance,
    );
    if (!play || _focus.yieldedBy(AudioOutput.queue)) return true;
    await _resumeInLane();
    return true;
  }

  /// Whether an advance the engine reported plays when the lane carries it
  /// out: the newest pause or play run in the lane since the report decides;
  /// with none, what held at the report ([atReport]).
  bool _advancePlays({required int commandsAtReport, required bool atReport}) =>
      _transportCommands == commandsAtReport ? atReport : _newestCommandPlays;

  void _scheduleForwardHydration() {
    final sessionId = state.queue.sessionId;
    if (sessionId == null) return;
    _window.scheduleForwardHydration(
      sessionId: sessionId,
      totalCount: state.queue.totalCount,
      currentPlayPosition: state.queue.currentPlayPosition,
      context: _hydrationContext(),
      apply: _applyHydration,
    );
  }

  void _watchShownTrack() {
    _shownTrack = ShownTrackWatch(
      _queueRepo,
      _onShownTrackStored,
      _reportTaskFailure,
    );
    listenSelf((_, next) => _shownTrack.follow(next.queue));
  }

  /// The stored row of the shown entry was read, or has changed. Published in
  /// the lane: a step there that read an older row must not come last.
  void _onShownTrackStored(QueueTrackEntry entry) {
    if (state.shows(entry.track)) return;
    _runTask('shown track', () async {
      final stored = _shownTrack.stored;
      if (stored == null) return;
      state = state.copyWith(playback: state.refreshed(stored).playback);
    });
  }

  /// A report about an entry the engine has left by now changes nothing.
  Future<void> _onCurrentItemChanged(int? currentItemId) async {
    if (_stopInProgress || currentItemId != _player.currentItemId) return;

    final sessionId = state.queue.sessionId;
    if (sessionId == null || currentItemId == null) return;

    final currentTrack = await _queueRepo.getTrackForItem(
      sessionId,
      currentItemId,
    );
    if (currentTrack == null) return;

    if (state.queue.currentItemId == currentTrack.itemId &&
        state.queue.currentPlayPosition == currentTrack.playPosition &&
        state.playback.currentTrack?.uuidId == currentTrack.track.uuidId) {
      return;
    }

    // Another track: a place remembered at a stop for another server was
    // the old track's.
    _stoppedForServerBlock = null;
    state = state.showing(currentTrack);
    await _persistPlaybackCursor(resetPosition: true);
    _scheduleForwardHydration();
    if (_unfinishedEdit != null) _runTask('queue edit', _finishStoredEdit);
  }

  /// Every async task started from a listener runs in the lane with an
  /// error sink: logged and published as a diagnostic.
  void _runTask(String task, Future<void> Function() body) =>
      _offLaneTask(task, () => _serialize(body));

  /// Slow work that must not hold the lane (network checks), with the same
  /// error sink; whatever it decides is applied through [_runTask].
  void _offLaneTask(String task, Future<void> Function() body) {
    void report(Object error, StackTrace stack) =>
        _reportTaskFailure(task, error, stack);

    final settled = body().catchError(report);
    try {
      onTask?.call(task, settled);
    } catch (error, stack) {
      report(error, stack);
    }
    unawaited(settled);
  }

  void _reportTaskFailure(String task, Object error, StackTrace stack) {
    developer.log(
      'Playback task "$task" failed',
      name: 'QueuePlayer',
      error: error,
      stackTrace: stack,
    );
    _issues.publish(PlaybackTaskFailed(task, error));
  }

  // One failure run: sources already acted on, items already
  // skipped. Reset by a new session or once a source plays.
  final Set<int> _attemptedSources = {};
  final Set<int> _failedItems = {};
  bool _recoveryExhausted = false;

  /// Bumped when a failure run ends by a move, a new seed or a source
  /// playing: a classification that started in an earlier run is stale.
  int _failureRun = 0;

  static const _maxRebuildsPerRun = 3;

  /// Rebuilds after diverging engine command failures in this run.
  int _rebuildsInRun = 0;

  /// A command failure diverged the engine: its playlist is not trusted
  /// until the next seed.
  bool _engineDiverged = false;

  /// The item the last certain engine observation named: the engine's
  /// position belongs to it.
  int? _lastSettledItemId;

  /// Where a streamed current track stood when another server answering at
  /// the address stopped it: the engine's position does not survive that
  /// stop. Used once, when the bound server is verified again and the same
  /// track is still current; a seek or a move to another track makes it
  /// void. Written only in the lane.
  ({int sessionId, int itemId, Duration position})? _stoppedForServerBlock;

  /// Where [stop] left the current entry. A stopped engine does not know it any
  /// more: what it reports is not published, and the next command that needs it
  /// seeds it again ([_engineDiverged]). Null while it is seeded.
  ({int itemId, Duration position})? _stopped;

  void _engineSeeded(int itemId, String trackUuid) {
    _seed = (
      revision: _player.playlistRevision,
      itemId: itemId,
      trackUuid: trackUuid,
    );
    _engineDiverged = false;
    if (_stopped != null) _recoveryExhausted = false;
    _stopped = null;
  }

  bool get _reportsIgnored => _stopInProgress || _stopped != null;

  /// Starts a new rebuild run. Separate from [_resetFailureRun], which also
  /// resets when a source plays: a rebuild that plays and fails again must
  /// still count toward the bound.
  void _startRebuildRun() => _rebuildsInRun = 0;

  /// The current item's stream failed transiently while online: going
  /// offline skips it. Part of the failure run.
  ({int sessionId, int itemId})? _transientStreamFailure;

  /// The latest seed: its playlist revision (its load events carry it) and
  /// the item it seeded, which is what a failed load is about (the
  /// published state may not have caught up yet after a rebase).
  ({int revision, int itemId, String trackUuid})? _seed;

  /// A download that failed to play online and now streams, waiting for
  /// evidence before it is marked damaged: the stream of
  /// the same item playing shows the device can play audio, so the file is
  /// at fault. Anything else (the stream fails too, the user moves on, a new
  /// session) drops the suspicion without a mark, so a platform failure can
  /// never mark downloads. Offline nothing is suspected or marked.
  ({int sessionId, int itemId, String trackUuid, String path})? _damageEvidence;

  void _dropDamageEvidence() {
    final evidence = _damageEvidence;
    if (evidence == null) return;
    _damageEvidence = null;
    _localSources.clearSuspect(evidence.trackUuid, evidence.path);
  }

  void _resetFailureRun({bool staleChecks = true}) {
    if (staleChecks) _failureRun++;
    _dropDamageEvidence();
    _attemptedSources.clear();
    _failedItems.clear();
    _recoveryExhausted = false;
    _transientStreamFailure = null;
  }

  /// Whether playback went on since the failure of [itemId], or gave up.
  bool _recoveryIsStale(int sessionId, int itemId) =>
      state.queue.sessionId != sessionId ||
      state.queue.currentItemId != itemId ||
      _recoveryExhausted;

  void _rescueStreamFailureOffline() {
    final failure = _transientStreamFailure;
    if (failure == null) return;
    _transientStreamFailure = null;
    _runTask('offline stream rescue', () async {
      if (_recoveryIsStale(failure.sessionId, failure.itemId)) return;
      await _skipFailedItem(failure.sessionId, failure.itemId);
    });
  }

  void _onLoadEvent(EngineLoadEvent event) {
    if (event.outcome != EngineLoadOutcome.failed) return;
    // A load belongs to its seed; later structural bumps (a refresh, a
    // quality rebuild) do not make its failure stale, a newer seed does.
    final seed = _seed;
    if (seed == null || event.playlistRevision != seed.revision) return;
    // The failing source's own identity (what the engine built), not the
    // catalog plan; a fake engine without one is treated as a stream.
    final source = event.source;
    final itemId = source?.itemId ?? seed.itemId;
    final trackUuid = source?.trackUuid ?? seed.trackUuid;
    final sourcePath = source?.localPath;
    _offLaneTask(
      'load failure',
      () => _onSourceFailure(
        itemId: itemId,
        trackUuid: trackUuid,
        sourcePath: sourcePath,
        sourceKey: -event.playlistRevision,
        uncertain: false,
        errorCode: event.errorCode,
        errorMessage: event.errorMessage,
      ),
    );
  }

  /// Classifies a failed source off the lane (the check may wait on the
  /// network; pause, stop and focus loss must not), then applies the
  /// recovery in the lane only if the same item is still current. It is
  /// classified by what the failing source loaded ([sourcePath]: its local
  /// file, null for a stream), not the catalog's current path, which may
  /// have changed since (a download committed meanwhile). A confirmed
  /// missing or damaged file (the damaged one is kept) falls
  /// back to the stream online (never the same missing URI) or is skipped
  /// offline; a confirmed gone track is skipped; a transient stream failure
  /// is skipped offline (now, or once the app goes offline); other transient
  /// and unknown failures never skip. A failure run that would return to an
  /// item it already skipped stops instead of looping.
  Future<void> _onSourceFailure({
    required int? itemId,
    required String? trackUuid,
    required String? sourcePath,
    required int? sourceKey,
    required bool uncertain,
    int? errorCode,
    String? errorMessage,
  }) async {
    final sessionId = state.queue.sessionId;
    if (sessionId == null || _recoveryExhausted) return;
    if (uncertain || itemId == null) {
      _issues.publish(
        PlaybackSourceFailed(
          null,
          SourceFailureKind.unknown,
          errorCode: errorCode,
          errorMessage: errorMessage,
        ),
      );
      return;
    }
    // A source reported again is not classified (or probed) again.
    if (sourceKey != null && !_attemptedSources.add(sourceKey)) return;
    // The stream standing in for a suspected download failed too: there is
    // no evidence against the file.
    final evidence = _damageEvidence;
    if (evidence != null &&
        sourcePath == null &&
        evidence.sessionId == sessionId &&
        evidence.itemId == itemId) {
      _dropDamageEvidence();
    }
    final run = _failureRun;
    // The entry joins the catalog: a tombstoned track has none, but the
    // failing source's identity still names it.
    final entry = await _queueRepo.getPlaybackEntryForItem(sessionId, itemId);
    final uuid = entry?.uuidId ?? trackUuid;
    if (uuid == null) return;
    final (:kind, :newVersion) = await _classifier.classify(
      trackUuid: uuid,
      filePath: sourcePath,
      streamedVersion: null,
      uncertain: false,
    );
    // The listener moved on (every user move and new seed starts a new run)
    // or the run ended while this was checked: stale, nothing is written. A
    // natural advance is not a move.
    if (state.queue.sessionId != sessionId || _failureRun != run) return;
    if (kind == SourceFailureKind.missingLocalFile) {
      // The catalog stops claiming the download, so every later rebuild
      // (rebase, refresh, reseed) loads the stream, and a later failure is
      // classified as a stream failure. (Only that path: a newer download
      // is kept.)
      await reportIssues([LocalFileMissing(uuid, sourcePath!)]);
    } else if (kind == SourceFailureKind.damagedLocalFile && !_isOffline) {
      // A present download that failed is only suspected: it streams
      // (the recovery below) and is marked damaged once that stream plays.
      // Offline it is skipped and never marked: a platform failure there
      // would else mark every download in the run.
      _dropDamageEvidence();
      _localSources.suspect(uuid, sourcePath!);
      _damageEvidence = (
        sessionId: sessionId,
        itemId: itemId,
        trackUuid: uuid,
        path: sourcePath,
      );
    }
    _issues.publish(
      PlaybackSourceFailed(
        uuid,
        kind,
        errorCode: errorCode,
        errorMessage: errorMessage,
      ),
    );
    // A stream (no recorded download) that fails transiently: offline, it is
    // unavailable like any streaming item and is skipped to the next
    // downloaded one; online it never skips, but going offline
    // later still rescues it. The classifier's own track check may be what
    // took the app offline, so offline is read after classifying.
    final streamed = sourcePath == null;
    if (kind == SourceFailureKind.transient && streamed) {
      if (_isOffline) {
        _runTask('source recovery', () async {
          if (_recoveryIsStale(sessionId, itemId)) return;
          await _skipFailedItem(sessionId, itemId);
        });
      } else {
        _transientStreamFailure = (sessionId: sessionId, itemId: itemId);
      }
      return;
    }
    if (kind == SourceFailureKind.transient ||
        kind == SourceFailureKind.unknown) {
      return;
    }
    _runTask('source recovery', () async {
      if (_recoveryIsStale(sessionId, itemId)) return;
      await _recover(sessionId, itemId, entry, kind);
    });
  }

  Future<void> _recover(
    int sessionId,
    int itemId,
    QueuePlaybackEntry? entry,
    SourceFailureKind kind,
  ) async {
    switch (kind) {
      case SourceFailureKind.replacedOnServer:
      case SourceFailureKind.transient:
      case SourceFailureKind.unknown:
        return;
      case SourceFailureKind.missingLocalFile ||
              SourceFailureKind.damagedLocalFile
          when !_isOffline && entry != null:
        await _player.refreshLoadedSourcesForAvailabilityChanges([
          // The stream stand-in: no file, but its codecs, so an "original"
          // stream of a codec this device can't decode streams transcoded.
          // A copy, not a re-read: a newer download is not picked up here.
          entry.withoutDownload(),
        ]);
        return;
      case SourceFailureKind.missingLocalFile:
      case SourceFailureKind.damagedLocalFile:
      case SourceFailureKind.gone:
        await _skipFailedItem(sessionId, itemId);
    }
  }

  Future<void> _skipFailedItem(int sessionId, int itemId) async {
    _failedItems.add(itemId);
    final target = await _resolveAdvanceTarget(
      sessionId: sessionId,
      direction: PlayOrderDirection.forward,
    );
    if (target == null || _failedItems.contains(target.entry.itemId)) {
      _recoveryExhausted = true;
      await _player.stop();
      _setPlayWhenReady(false);
      // No summary issue: each failed item already published its
      // PlaybackSourceFailed.
      developer.log(
        target == null
            ? 'Recovery stopped: no playable item after the failed one'
            : 'Recovery stopped: every item in the failure run failed',
        name: 'QueuePlayer',
      );
      return;
    }
    // Re-seeded, not seeked: after a failed load the
    // plugin sits idle with its platform deactivated, and on macOS a seek
    // (or a later play) never loads the target. A new seed replaces the
    // playlist, does not wait behind the failed native work, and loads.
    await _ensureItemLoaded(
      sessionId,
      target.entry,
      sourceKind: target.sourceKind,
      cause: PlaybackTransitionCause.naturalAdvance,
      reseed: true,
    );
    if (state.playback.playWhenReady) await _player.play();
  }

  /// The stream standing in for a suspected download plays: the device
  /// plays audio, so the file is damaged. Marked off the lane;
  /// the suspicion stays until the mark is written, so no rebuild meanwhile
  /// returns to the file.
  void _checkDamageEvidence(PlaybackObservation observation) {
    final evidence = _damageEvidence;
    final source = observation.source;
    if (evidence == null ||
        source == null ||
        !observation.playing ||
        observation.processingState != EngineProcessingState.ready ||
        state.queue.sessionId != evidence.sessionId ||
        source.itemId != evidence.itemId ||
        source.localPath != null) {
      return;
    }
    _damageEvidence = null; // confirmed: a reset no longer drops it
    _offLaneTask('damage mark', () async {
      await _downloadFaults.damaged(evidence.trackUuid, evidence.path);
      _localSources.clearSuspect(evidence.trackUuid, evidence.path);
    });
  }

  void _onObservation(PlaybackObservation observation) {
    if (_reportsIgnored || observation.uncertain) return;
    _lastSettledItemId = observation.source?.itemId;
    _checkDamageEvidence(observation);
    final playingItem = observation.source?.itemId;
    if (observation.playing &&
        observation.processingState == EngineProcessingState.ready &&
        playingItem != null &&
        !_failedItems.contains(playingItem) &&
        (_attemptedSources.isNotEmpty || _failedItems.isNotEmpty)) {
      _resetFailureRun(); // a source plays: the failure run is over
    }
    final itemId = observation.source?.itemId;
    if (itemId == null || itemId != state.queue.currentItemId) return;
    if (observation.duration == state.playback.measuredDuration) return;
    state = state.copyWith(
      playback: state.playback.copyWith(measuredDuration: observation.duration),
    );
  }

  /// The engine is the authoritative echo of desired transport (it also
  /// clears it at the end of the queue); both axes are published as
  /// reported, plus the derived status.
  void _onPlayerStateChanged(EngineTransportState playerState) {
    _engineReportsPlaying = playerState.playing;
    if (playerState.processingState == EngineProcessingState.ready) {
      _endAccepted = false;
      _queueEnd = null;
    }
    if (_reportsIgnored) return;
    final completed =
        playerState.processingState == EngineProcessingState.completed;
    // Only a new end is handled. A new real end needs the engine to have
    // played since the accepted one (been ready), so a completed with no
    // ready since is the same end re-reported (e.g. the wrap's own playlist
    // edit settling) and is dropped. A completion masked by a pending insert
    // and re-reported at its settle was never accepted, so it is handled.
    // The task also drops out if the queue or the engine's item moved on
    // since the report (a wrap's own playlist edit, or a new queue
    // activating).
    if (completed &&
        state.playback.processing != EngineProcessingState.completed) {
      final endedSession = state.queue.sessionId;
      final endedItem = _player.currentItemId;
      if (endedItem != null && !_endAccepted) {
        _endAccepted = true;
        _queueEnd = null;
        final endedSince = _clock.stopwatch();
        // Read before this report is published below: the engine clears its
        // desired play as it reports the end.
        final playingAtReport = state.playback.playWhenReady;
        final commandsAtReport = _transportCommands;
        _runTask(
          'engine ended',
          () => _onEngineEnded(
            endedSession,
            endedItem,
            endedSince,
            playingAtReport: playingAtReport,
            commandsAtReport: commandsAtReport,
          ),
        );
      }
    }
    final next = state.playback.copyWith(
      playWhenReady: playerState.playing,
      processing: playerState.processingState,
      // Without a session there is nothing to pause: a late engine echo
      // (after the queue was emptied) never shows a paused player.
      status: completed || state.queue.sessionId == null
          ? PlayerStatus.idle
          : PlayerStatus.of(playerState),
    );
    final previous = state.playback;
    if (next.playWhenReady == previous.playWhenReady &&
        next.processing == previous.processing &&
        next.status == previous.status) {
      return;
    }
    state = state.copyWith(playback: next);
  }

  void _onPositionChanged(Duration position) {
    // Like the other engine listeners: a report that arrives while a stop
    // (or a quiesce, for good) is in progress, or after it, is not published.
    if (_reportsIgnored) return;
    state = state.copyWith(
      playback: state.playback.copyWith(position: position),
    );

    // Once a quiesce closed admission, nothing is persisted any more.
    if (_admissionClosed) return;
    final since = _sinceCursorSave;
    if (since == null || since.elapsed > const Duration(seconds: 5)) {
      _sinceCursorSave = _clock.stopwatch();
      // Through the lane: a save never interleaves a structural operation
      // and reads the state that operation leaves behind.
      _runTask('cursor save', _persistPlaybackCursor);
    }
  }

  Future<void> _persistPlaybackCursor({bool resetPosition = false}) =>
      _saved.savePlace(
        state.queue,
        resetPosition ? Duration.zero : state.playback.position,
      );

  /// Runs [action] on the playback lane. Once a quiesce has closed
  /// admission (`stopping`/`quiesced`) nothing is admitted: the action is
  /// dropped and a completed future returned.
  Future<void> _serialize(Future<void> Function() action) {
    if (_admissionClosed) return Future.value();
    final future = _mutationTail.then((_) => action());
    _mutationTail = future.catchError((_) {});
    return future;
  }

  void _invalidateQueueTracks() {
    state = state.copyWith(
      queue: state.queue.copyWith(queueVersion: state.queue.queueVersion + 1),
    );
  }

  void _setPlayWhenReady(bool value) {
    state = state.copyWith(
      playback: state.playback.copyWith(playWhenReady: value),
    );
  }

  void _setPlaybackStatus(PlayerStatus status) {
    state = state.copyWith(playback: state.playback.copyWith(status: status));
  }
}
