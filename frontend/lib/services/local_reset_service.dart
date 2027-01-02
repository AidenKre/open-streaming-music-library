import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/api/auth_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/preview_player.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:frontend/services/dead_sign_in_records.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/history/history_providers.dart';
import 'package:frontend/services/history/listen_recorder.dart';
import 'package:frontend/services/local_resettable.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/queue_warm_service.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/session/known_servers.dart';
import 'package:frontend/services/session_event_log.dart';
import 'package:frontend/services/storage/owned_file_cleanup_providers.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:riverpod/misc.dart' show ProviderBase;
import 'package:riverpod/riverpod.dart';

/// Coordinates a full local reset of frontend-owned state in three steps:
///
///  1. **Fence** (first, awaited): bump the in-memory [generation]
///     synchronously, then delete the binding row so every in-flight
///     durable write becomes a no-op. If the delete fails, the reset aborts
///     with [LocalResetAbortedException] before quiesce or wipe.
///  2. **Quiesce** (best effort, bounded by [quiesceTimeout] each): the
///     [localQuiescablesProvider] participants, in list order, stop timers
///     and settle in-flight work. Failures and timeouts are reported but
///     never block the wipe: the fence already protects the new store.
///  3. **Wipe**: [localResettablesProvider] sorted by descending
///     [LocalResettable.resetPriority], each step inside its own try/catch
///     so a failure in one subsystem cannot strand the rest in a
///     half-reset state.
///
/// A durable `resetPending` flag is saved before the fence and cleared only
/// once every wipe step succeeded. A reset the app was killed in, or whose
/// wipe failed, is finished by [completePendingReset] at the next launch or
/// login, before anything binds or syncs, so the next server can never adopt
/// the old store.
///
/// Quiesce and wipe failures are aggregated into one [LocalResetException].
/// A new subsystem joins with an entry in [localQuiescablesProvider], and by
/// implementing [LocalResettable] (or adding a thin adapter) and registering
/// in [localResettablesProvider] — no edits to this class required.
class LocalResetService {
  LocalResetService(
    this._ref, {
    this.quiesceTimeout = const Duration(seconds: 5),
  });

  final Ref _ref;
  final Duration quiesceTimeout;

  /// The in-memory session generation, bumped synchronously
  /// when a reset starts. In-memory work started before a reset compares it
  /// to drop its result (durable writes are fenced by the binding row
  /// instead); the scope rebuild discards everything else. Bumped by [reset],
  /// [signOut] and [completePendingReset]. Its readers today drop a server
  /// answer that arrives after a reset or a log-out: in
  /// `settings_service.dart` the stream-quality reconcile
  /// (`SettingsNotifier._syncQualityFromBackend`) and the stream-quality
  /// change (`SettingsNotifier.setStreamQualityFull`, which also never sends a
  /// change that still waits), and in `app_info_service.dart` the capabilities
  /// cache (`AppInfoService.load`).
  /// In `last_syncs.dart` a run started before one reports nothing (`SyncRun`).
  int get generation => _generation;
  int _generation = 0;

  /// The Disconnect confirmation's "will be lost" lines: those of each
  /// [LossReporter], in registry order. A
  /// reporter that fails is unknown, not zero: it contributes
  /// [uncountedLossSummary] (once per call) instead of being dropped, so this
  /// never throws because of a reporter.
  Future<List<String>> pendingLossSummaries() async {
    final List<LossReporter> reporters;
    try {
      reporters = _ref.read(lossReportersProvider);
    } catch (_) {
      // Reporters that cannot even be built are unknown too: the sheet
      // still opens, saying so.
      return const [uncountedLossSummary];
    }
    final summaries = <String>[];
    var uncounted = false;
    for (final reporter in reporters) {
      try {
        summaries.addAll(await reporter.pendingLosses());
      } catch (error) {
        if (error is PartlyCounted) summaries.add(error.known);
        if (!uncounted) summaries.add(uncountedLossSummary);
        uncounted = true;
      }
    }
    return summaries;
  }

  static const uncountedLossSummary =
      'Some unsent changes could not be counted';

  /// The SharedPreferences key of the durable reset marker. The prefs wipe
  /// keeps it; only a fully successful wipe removes it.
  static const resetPendingKey = 'resetPending';

  /// A reset started and has not finished its wipe (killed, or a wipe step
  /// failed): [completePendingReset] must run before anything binds. The
  /// app only ever saves `true`, so a value of another type also means a
  /// reset was started.
  Future<bool> hasPendingReset() async {
    final prefs = await _ref.read(sharedPreferencesProvider.future);
    final marker = prefs.get(resetPendingKey);
    return marker is bool ? marker : marker != null;
  }

  /// Whether the session token may be sent to the revoke target: the app is
  /// not offline (after an outage the host at the saved address is in doubt,
  /// a network switch can put another host there), and the gate
  /// verified the bound instance at the revoke client's base URL in this
  /// scope and no check failed since (a re-probe in flight doesn't forget
  /// it). Read before the gate is stopped or closed.
  bool _gateVerified() =>
      !_ref.read(offlineModeProvider) &&
      _ref
          .read(serverBindingGateProvider)
          .maySendTokenTo(_ref.read(apiClientProvider).baseUrl);

  /// The one-shot revoke client, taken at the same
  /// entry point as [_gateVerified] while the lenient revoke rule holds; null
  /// when it does not.
  ApiClient? _takeRevoker(bool verified) =>
      verified ? _ref.read(apiClientProvider).revokeOnceClient() : null;

  /// Revokes the scope's session, best effort, when signed in and a revoker
  /// was taken.
  Future<void> _revokeWith(ApiClient? revoker) async {
    if (revoker != null && _ref.read(credentialsProvider) != null) {
      await revokeBestEffort(revoker);
    }
  }

  Future<void> reset() async {
    final verified = _gateVerified();
    final revoker = _takeRevoker(verified);
    // 1. Fence. The generation bump happens before the first await. The
    // pending marker is saved first: a kill from here on is finished by the
    // next launch.
    _generation++;
    try {
      final prefs = await _ref.read(sharedPreferencesProvider.future);
      if (!await prefs.setBool(resetPendingKey, true)) {
        throw StateError('the reset marker could not be saved');
      }
      await _fence();
    } catch (e) {
      // A wipe would most likely fail too: report and stop. (A saved marker
      // makes the next launch wipe anyway, as the user asked for.)
      throw LocalResetAbortedException(e);
    }
    _stopGate();

    final failures = <LocalResetFailure>[];

    // 2. Quiesce.
    await _quiesceAll(failures);

    // Disconnect also revokes the session (best effort), once the fence held
    // and old-scope work is quiesced, before the wipe deletes the credentials.
    await _revokeWith(revoker);

    // 3. Wipe.
    await _wipe(failures);
    if (failures.isNotEmpty) {
      throw LocalResetException(failures);
    }
  }

  /// Logout: not a reset, so no marker and no wipe. Bumps the
  /// generation, quiesces (playback admission first, then listens and
  /// history, so the last checkpoint lands), rotates the binding token so
  /// late writes from the old scope are no-ops (not when [keepUnsent] and the
  /// token could not be noted: its records then stay the current token's, for
  /// the next login), stops the gate, revokes the
  /// session best effort, and deletes the stored credentials. Right after the
  /// rotation, earlier sign-ins' upload and deletion records are removed
  /// (best effort, local only), unless [keepUnsent]: then they stay for the
  /// same user's next login. The saved URL
  /// and every local store stay. Every step runs even if an earlier one
  /// fails; failures (quiesce ones flagged) are thrown together, except that
  /// quiesce failures alone do not throw.
  Future<void> signOut({bool keepUnsent = false}) async {
    final verified = _gateVerified();
    final revoker = _takeRevoker(verified);
    _generation++;
    final failures = <LocalResetFailure>[];
    await _quiesceAll(failures);
    // The kept records are found again by their token after the rotation.
    var rotates = true;
    try {
      final dead = _ref.read(deadSignInRecordsProvider);
      if (keepUnsent) {
        final row = await _ref.read(serverBindingRepositoryProvider).current();
        if (row != null) await dead.keepForNextLogin(row.localBindingId);
      } else {
        await dead.forgetKept();
      }
    } catch (e) {
      rotates = !keepUnsent;
      developer.log(
        'kept sign-in token not updated: ${e.runtimeType}',
        name: 'LocalResetService',
      );
    }
    try {
      final record = rotates
          ? await _ref.read(serverBindingRepositoryProvider).rotate()
          : null;
      if (record != null && !keepUnsent) {
        // Earlier sign-ins' upload and deletion records are fenced for good;
        // dropping them must never fail the log-out.
        try {
          await _ref
              .read(deadSignInRecordsProvider)
              .removeAllBut(record.localBindingId);
        } catch (e) {
          developer.log(
            'dead sign-in records not removed: ${e.runtimeType}',
            name: 'LocalResetService',
          );
        }
      }
    } catch (e, st) {
      failures.add(LocalResetFailure(ServerBindingRepository, e, st));
    }
    closeGateForGood();
    await _revokeWith(revoker);
    try {
      await _ref.read(credentialStoreProvider).delete();
    } catch (e, st) {
      failures.add(LocalResetFailure(CredentialStore, e, st));
    }
    final result = LocalResetException(failures);
    if (result.wipeFailed) throw result;
  }

  /// Finishes a reset that never completed its wipe: the
  /// app was killed during it, or a wipe step failed. Fence and wipe again,
  /// without quiescing: no signed-in work runs yet. The cold-start recovery
  /// may already run in this scope and is not stopped: its two local members
  /// are the owned-file cleanup, whose pass is fenced by the binding row, and
  /// the download reconcile, which clears file paths of rows the wipe deletes
  /// and whose time is dropped by the new generation. A new recovery member
  /// that writes unfenced rows would break this. Clears the marker only when
  /// the whole wipe succeeds; throws like [reset] otherwise.
  Future<void> completePendingReset() async {
    _generation++;
    try {
      await _fence();
    } catch (e) {
      throw LocalResetAbortedException(e);
    }
    _stopGate();
    final failures = <LocalResetFailure>[];
    await _wipe(failures);
    if (failures.isNotEmpty) {
      throw LocalResetException(failures);
    }
  }

  /// The fence: deletes the binding row. A database of another schema
  /// version cannot be written, so its file is deleted instead
  /// ([AppDatabase.discardRefusedFile], after the reset marker was saved)
  /// and the fence runs on the fresh database that replaces it; the wipe
  /// then goes on as usual.
  Future<void> _fence() async {
    final binding = _ref.read(serverBindingRepositoryProvider);
    try {
      await binding.fence();
    } catch (e) {
      if (databaseVersionRefusalIn(e) == null) rethrow;
      await _ref.read(databaseProvider).discardRefusedFile();
      await binding.fence();
    }
  }

  /// Closes the scope's binding gate for good (not just stopped): no
  /// recovery edge may restart it and hand the scope's token to old-scope
  /// runners. Log-out uses it, and a launch that deleted the stored sign-in
  /// while the scope still holds it.
  void closeGateForGood() {
    final gate = _ref.read(serverBindingGateProvider);
    gate.stop(); // back to idle: a closed gate keeps its last state
    gate.dispose();
  }

  /// The fence stops local writes; the gate must stop handing out the old
  /// verified token too, or a request started now (an edit flush, a sync)
  /// would still reach the server with what the user was told is lost.
  void _stopGate() {
    if (_ref.exists(serverBindingGateProvider)) {
      _ref.read(serverBindingGateProvider).stop();
    }
  }

  /// Stops the [localQuiescablesProvider] participants in list order
  /// (playback first), each bounded by [quiesceTimeout]. A failure or a
  /// timeout is recorded, never thrown: stopping never blocks what follows.
  Future<void> _quiesceAll(List<LocalResetFailure> failures) async {
    for (final q in _ref.read(localQuiescablesProvider)) {
      try {
        await q.quiesce().timeout(quiesceTimeout);
      } catch (e, st) {
        failures.add(LocalResetFailure.quiesce(q.quiesceName, e, st));
      }
    }
  }

  /// Runs every wipe step, then clears the pending marker if all of them
  /// succeeded. A marker that can't be cleared is reported (else a later
  /// launch would wipe the next session).
  Future<void> _wipe(List<LocalResetFailure> failures) async {
    var wiped = true;
    for (final r in _ref.read(localResettablesProvider)) {
      try {
        await r.resetLocalState();
      } catch (e, st) {
        // Continue — one broken subsystem must not strand the rest in a
        // half-reset state. Failures are aggregated and rethrown below so
        // the caller can surface the partial-reset condition to the user.
        failures.add(LocalResetFailure(r.runtimeType, e, st, participant: r));
        wiped = false;
      }
    }
    if (!wiped) return; // the marker stays: the next launch wipes again
    try {
      final prefs = await _ref.read(sharedPreferencesProvider.future);
      if (!await prefs.remove(resetPendingKey)) {
        throw StateError('the reset marker could not be cleared');
      }
    } catch (e, st) {
      failures.add(LocalResetFailure(LocalResetService, e, st));
    }
  }
}

/// What a failed step was to do.
enum ResetFailureKind {
  /// Keep late writes out of the new store. The reset ended there: nothing was
  /// stopped or wiped.
  fence,

  /// Stop running work. The wipe still ran, and the fence keeps late work out
  /// of the new store, so nothing was left behind.
  stop,

  /// Delete local data, or any other step that leaves something behind or
  /// undone: a log-out's token rotation, a sign-in that could not be saved.
  wipe,

  /// Clear the mark of the started reset, after every wipe step succeeded.
  marker,
}

/// One subsystem's failure during [LocalResetService.reset]. Kept as a
/// distinct type so callers can introspect which steps failed without
/// parsing strings.
class LocalResetFailure {
  LocalResetFailure(
    Type this.subsystem,
    this.error,
    this.stackTrace, {
    this.participant,
  }) : step = '$subsystem',
       quiesce = false;

  /// The [Quiescable] named [step] failed to stop or timed out.
  LocalResetFailure.quiesce(this.step, this.error, this.stackTrace)
    : subsystem = null,
      participant = null,
      quiesce = true;

  ResetFailureKind get kind => throw UnimplementedError();

  /// What the report calls the step that failed.
  final String step;

  /// A quiesce step failed or timed out: the wipe still ran, and the fence
  /// keeps its late work out of the new store, so nothing was left behind.
  final bool quiesce;

  /// Null for a quiesce step, which has only its name.
  final Type? subsystem;

  /// The participant that failed, when known (lets callers ask what was
  /// left behind, e.g. whether the database wipe failed).
  final Object? participant;
  final Object error;
  final StackTrace stackTrace;

  @override
  String toString() => '$step: $error';
}

/// Thrown by [LocalResetService.reset] when at least one subsystem failed
/// to reset. All other subsystems still ran — a partial reset is the
/// design, not a bug — but the caller MUST treat the overall reset as
/// failed so it does not lie to the user about cleanup having succeeded.
class LocalResetException implements Exception {
  LocalResetException(this.failures);

  final List<LocalResetFailure> failures;

  /// Every failure is a stopping (quiesce) step: every other step ran (for a
  /// reset, the wipe; the fence keeps late work out of the new store), so
  /// nothing was left behind. True for an empty list.
  bool get quiesceOnly => failures.every((f) => f.quiesce);

  /// A step other than stopping failed, so something may be left behind or
  /// undone: a wipe step, the fence, the reset marker, a log-out's token
  /// rotation or credential delete, or a held sign-in that could not be
  /// saved. Always the opposite of [quiesceOnly].
  bool get wipeFailed => !quiesceOnly;

  /// The database wipe failed: the old catalog and sync cursors are still on
  /// the device.
  bool get databaseKept => failures.any((f) => f.participant is AppDatabase);

  @override
  String toString() =>
      'LocalResetException: ${failures.length} subsystem(s) failed to reset '
      '(${failures.join('; ')})';
}

/// The reset's fence (the binding-row delete) failed; nothing was quiesced
/// or wiped.
class LocalResetAbortedException implements Exception {
  LocalResetAbortedException(this.cause);
  final Object cause;

  @override
  String toString() => 'LocalResetAbortedException: fence failed ($cause)';
}

/// Quiesce participants, run in THIS order (no priority sort) after the
/// fence and before the wipe. Playback goes first and closes its admission at
/// once, so no later participant gets new work from it. Submissions go last:
/// uploads and deletions send through them.
final localQuiescablesProvider = Provider<List<Quiescable>>((ref) {
  /// Stops the service of [provider] if there is one; never builds it for
  /// that.
  _QuiesceStep ifBuilt<T>(
    String name,
    ProviderBase<T> provider,
    Future<void> Function(T service) stop,
  ) => _QuiesceStep(name, () async {
    if (ref.exists(provider)) await stop(ref.read(provider));
  });

  return <Quiescable>[
    _QuiesceStep(
      'playback',
      () => ref.read(queuePlayerProvider.notifier).quiesce(),
    ),
    ifBuilt('queue-warm', queueWarmServiceProvider, (s) => s.quiesce()),
    ifBuilt('listens', listenRecorderProvider, (s) => s.quiesce()),
    ifBuilt(
      'preview',
      previewPlayerProvider,
      (_) => ref.read(previewPlayerProvider.notifier).quiesce(),
    ),
    _QuiesceStep('history', () => _stopHistory(ref)),
    ifBuilt('uploads', uploadManagerProvider, (s) => s.quiesce()),
    _QuiesceStep('delete-jobs', () => stopDeleteJobs(ref)),
    ifBuilt(
      'owned-file-cleanup',
      ownedFileCleanupRunnerProvider,
      (s) => s.quiesce(),
    ),
    ifBuilt('submissions', durableSubmissionProvider, (s) => s.quiesce()),
  ];
});

class _QuiesceStep implements Quiescable {
  _QuiesceStep(this.quiesceName, this._stop);

  @override
  final String quiesceName;
  final Future<void> Function() _stop;

  @override
  Future<void> quiesce() => _stop();
}

/// Stops the triggers of the history runner, then waits out its pass in
/// flight. Never builds them just to stop them.
Future<void> _stopHistory(Ref ref) async {
  if (ref.exists(historySyncTriggersProvider)) {
    ref.read(historySyncTriggersProvider).dispose();
  }
  if (ref.exists(historyRunnerProvider)) {
    await ref.read(historyRunnerProvider).quiesce();
  }
}

/// Contributors to the Disconnect confirmation's "will be lost" copy, in
/// display order.
final lossReportersProvider = Provider<List<LossReporter>>((ref) {
  return <LossReporter>[
    ref.read(editOutboxProvider),
    _HistoryLossReporter(ref),
    UploadLossReporter(
      intents: ref.read(uploadIntentStoreProvider),
      binding: ref.read(serverBindingRepositoryProvider),
    ),
    DeleteJobsLossReporter(
      submissions: ref.read(durableSubmissionProvider),
      binding: ref.read(serverBindingRepositoryProvider),
    ),
  ];
});

final localResetServiceProvider = Provider<LocalResetService>((ref) {
  return LocalResetService(ref);
});

/// Subsystems registered for the full local-reset flow. Each entry is
/// either a class that implements [LocalResettable] directly (e.g.
/// [DownloadManager]) or a small adapter for stateless / third-party
/// reset steps (offline polling stop, SharedPreferences clear). The
/// [CredentialStore] is a participant too.
/// Playback is not wiped here: it is quiesced first
/// ([localQuiescablesProvider]).
///
/// Order in this list does not matter — [LocalResetService] sorts by
/// priority. Keeping the list flat (vs. spreading registration across
/// providers) makes the full set of reset steps greppable from one place.
final localResettablesProvider = Provider<List<LocalResettable>>((ref) {
  return <LocalResettable>[
    _OfflineExitResettable(ref),
    ref.read(downloadManagerProvider),
    ref.read(localCoverArtStoreProvider),
    ref.read(coverArtCacheProvider),
    ref.read(databaseProvider),
    _PrefsClearResettable(ref),
    ref.read(credentialStoreProvider),
    ?ref.read(sessionEventLogFileProvider),
  ];
});

// ── Adapters ────────────────────────────────────────────────────────────
//
// Adapters wrap reset steps whose owning class would not otherwise know
// about [LocalResettable] (Riverpod notifiers accessed via [Ref], the
// third-party SharedPreferences, the scope rebuild replaces the transport URL).
// Direct implementors live on the subsystem class itself.

class _OfflineExitResettable implements LocalResettable {
  _OfflineExitResettable(this._ref);
  final Ref _ref;

  @override
  Future<void> resetLocalState() async {
    // Cancel the health-poll timer without publishing an offline→online
    // transition. A normal `exitOffline()` here would trigger the app-level
    // recovery listener (sync + resume downloads) against state that is
    // mid-wipe — see comment on [OfflineModeNotifier.cancelOfflinePolling].
    _ref.read(offlineModeProvider.notifier).cancelOfflinePolling();
  }
}

class _PrefsClearResettable implements LocalResettable {
  _PrefsClearResettable(this._ref);
  final Ref _ref;

  @override
  Future<void> resetLocalState() async {
    final prefs = await _ref.read(sharedPreferencesProvider.future);
    // Everything but the servers signed in to before and the pending-reset
    // marker, which only a completed wipe removes (LocalResetService._wipe).
    // A key that cannot be removed does not keep the rest: they go, and the
    // step still fails (the marker stays, so the next launch tries again).
    final failed = <String>[];
    const kept = {LocalResetService.resetPendingKey, KnownServers.prefsKey};
    for (final key in prefs.getKeys().difference(kept)) {
      try {
        if (!await prefs.remove(key)) failed.add(key);
      } catch (_) {
        failed.add(key);
      }
    }
    if (failed.isNotEmpty) {
      throw StateError(
        'preferences ${failed.map((k) => '"$k"').join(', ')} '
        'could not be cleared',
      );
    }
  }
}

/// Unsent local history (pending upload, quarantined events included).
class _HistoryLossReporter implements LossReporter {
  _HistoryLossReporter(this._ref);
  final Ref _ref;

  static const _answerTimeout = Duration(seconds: 5);

  /// The library sync can find the server restored before the history sync has
  /// asked: until then the listens that the server lost do not count as unsent.
  /// Asks then, and returns false when the server did not answer.
  Future<bool> _askAfterLibraryRestore(HistoryRepository repository) async {
    if (!_ref.exists(trackSyncProvider) ||
        _ref.read(trackSyncProvider).value?.library is! ServerRestoredLine ||
        await repository.serverWasRestored()) {
      return true;
    }
    return _ref
        .read(historySyncServiceProvider)
        .pullNow()
        .timeout(_answerTimeout, onTimeout: () => false);
  }

  @override
  Future<List<String>> pendingLosses() async {
    final repository = _ref.read(historyRepositoryProvider);
    final answered = await _askAfterLibraryRestore(repository);
    final counts = await repository.counts();
    // Listens not yet saved as events (in progress, or a frozen failed
    // finalization) are unsent history too: the wipe deletes them.
    final drafts = (await repository.drafts()).length;
    final n = counts.pending + counts.quarantined + drafts;
    final line = n == 0 ? null : await _line(repository, n);
    if (answered) return [?line];
    if (line != null) throw PartlyCounted(line);
    throw StateError('the server did not say which listens it has');
  }

  Future<String> _line(HistoryRepository repository, int n) async {
    // Sent again, so the server may hold some of them.
    if (await repository.serverWasRestored()) {
      return countText(
        n,
        '1 history event that the restored server may not have',
        'history events that the restored server may not have',
      );
    }
    return countText(n, '1 unsent history event', 'unsent history events');
  }
}
