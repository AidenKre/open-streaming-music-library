part of '../session_service.dart';

/// Whether an interrupted reset still blocks, after the try to finish it.
enum _PendingReset {
  none(null),
  finished(null),
  notFinished(
    'An earlier reset could not finish clearing local data, so no server '
    'can be connected yet. Connecting tries again.',
  ),

  /// The marker could not be read: nothing was finished or skipped, and the
  /// next attempt asks again.
  unreadable(settingsUnreadableMessage);

  const _PendingReset(this.refusal);

  /// What the user is told instead of going on; null when nothing blocks.
  final String? refusal;
}

/// The question launch, connect and sign-in each ask before anything binds:
/// is a reset that never finished its wipe still pending? If so it is
/// finished first.
class _PendingResetCheck {
  _PendingResetCheck(this._ref);

  final Ref _ref;

  /// Finishes an interrupted reset, if there is one.
  Future<_PendingReset> completePendingReset() async {
    final resets = _ref.read(localResetServiceProvider);
    final bool pending;
    try {
      pending = await resets.hasPendingReset();
    } catch (_) {
      _ref.read(sessionEventLogProvider)(
        'Pending reset not checked: reason=marker_unreadable',
      );
      return .unreadable;
    }
    if (!pending) return .none;
    try {
      await resets.completePendingReset();
      return .finished;
    } catch (e, st) {
      _logFailedSteps(_ref, _failedSteps(e, st));
      _ref.read(sessionEventLogProvider)(
        'Pending reset not finished: reason=${_notFinishedReason(e)}',
      );
      return .notFinished;
    }
  }

  static String _notFinishedReason(Object e) => switch (e) {
    // A database of another schema version the fence could not get past.
    LocalResetAbortedException(:final cause) when isDatabaseRefusal(cause) =>
      'version_refused',
    LocalResetAbortedException() => 'fence_failed',
    // Every wipe step ran; only the marker could not be cleared.
    LocalResetException(:final failures)
        when failures.every((f) => f.kind == ResetFailureKind.marker) =>
      'marker_not_cleared',
    LocalResetException(databaseKept: true) => 'database_wipe_failed',
    LocalResetException() => 'wipe_failed',
    _ => 'unexpected_error',
  };
}

/// Thrown by [SessionService.resumeSavedSession] when the reset marker could
/// not be read; the controller shows the launch-fault screen.
class _PendingResetUnreadable implements Exception {
  @override
  String toString() => 'the reset marker could not be read';
}

/// The steps that failed in a reset that threw [error]. Anything but a
/// [LocalResetException] counts as the fence: nothing may be assumed wiped.
LocalResetException _failedSteps(Object error, StackTrace stackTrace) =>
    error is LocalResetException
    ? error
    : LocalResetException([
        LocalResetFailure(
          LocalResetService,
          error,
          stackTrace,
          kind: ResetFailureKind.fence,
        ),
      ]);

/// One session-log line per failed step: its name, its kind and the error's
/// type. Never the error's text (it may name a path); the user sees a fixed
/// sentence.
void _logFailedSteps(Ref ref, LocalResetException failure) {
  final log = ref.read(sessionEventLogProvider);
  for (final f in failure.failures) {
    log(
      'Reset step failed: step=${f.step} kind=${f.kind.name} '
      'error=${f.error.runtimeType}',
    );
  }
}

/// The resets a user asks for, and what each may save afterwards. Every
/// place in this library that judges a reset's result is in this file:
/// [_reset] makes the `aborted` flag; [confirmHeldSignIn] and
/// [resetForNewServer] read it together with the [LocalResetException]
/// getters; [SignInNotSavedFailure.noticeFor] picks the notice. Log-out and
/// the "will be lost" counts shown before a reset or a log-out are here too.
class _SessionResets {
  _SessionResets(this._ref, this._signInFlow);

  final Ref _ref;
  final _SignInFlow _signInFlow;

  /// Runs the local reset. [aborted]: the fence did not hold (or the reset
  /// failed unexpectedly), so nothing may be assumed wiped.
  Future<({LocalResetException? failure, bool aborted})> _reset() async {
    try {
      await _ref.read(localResetServiceProvider).reset();
      return (failure: null, aborted: false);
    } catch (e, st) {
      final failure = _failedSteps(e, st);
      _logFailedSteps(_ref, failure);
      return (failure: failure, aborted: e is! LocalResetException);
    }
  }

  /// Wipes local state. A partial reset is reported, never hidden; every
  /// step still runs (see [LocalResetService]).
  Future<LocalResetException?> resetLocalData() async =>
      (await _reset()).failure;

  /// The user confirmed connecting to the different server at [url]: reset
  /// local data, then save [url] (after the prefs wipe) so the rebuilt
  /// session binds to it and syncs. The URL is kept after a partial
  /// wipe too (the fence held), unless the database wipe failed; an aborted
  /// reset saves nothing.
  Future<LocalResetException?> resetForNewServer(String url) async {
    // With a sign-in held, this is the confirm of the different-server sheet.
    if (_signInFlow.isHolding) return confirmHeldSignIn();
    final (:failure, :aborted) = await _reset();
    // A failed database wipe leaves the old catalog and cursors behind:
    // binding the next server to them would mix libraries, so back to login.
    final databaseKept = failure?.databaseKept ?? false;
    if (!aborted && !databaseKept) {
      final prefs = await _ref.read(sharedPreferencesProvider.future);
      await prefs.setString(SessionService.serverUrlKey, url);
    }
    return failure;
  }

  /// The user chose Reset on the blocked banner: reset local data and keep
  /// the saved URL so the rebuilt session binds to the server there.
  Future<LocalResetException?> resetForBlockedServer() async {
    final prefs = await _ref.read(sharedPreferencesProvider.future);
    final url = prefs.getString(SessionService.serverUrlKey);
    return url == null ? resetLocalData() : resetForNewServer(url);
  }

  /// The user confirmed the held sign-in's reset sheet: run the local reset,
  /// then persist the held credentials only if no wipe step failed (quiesce
  /// failures do not count). The rebuild is the finished-reset path's, not
  /// this method's. When nothing is persisted the held session is revoked.
  /// Null failure when nothing was held or the reset was clean.
  Future<LocalResetException?> confirmHeldSignIn() async {
    final held = _signInFlow.takeHeld();
    if (held == null) return null;
    final (:failure, :aborted) = await _reset();
    if (!aborted && (failure == null || failure.quiesceOnly)) {
      try {
        await _signInFlow.persistSignIn(held);
      } catch (e, st) {
        await _signInFlow.revokeSignIn(held);
        return LocalResetException([
          ...?failure?.failures,
          SignInNotSavedFailure(e, st),
        ]);
      }
    } else {
      await _signInFlow.revokeSignIn(held);
    }
    return failure;
  }

  /// [keepUnsent]: see [LocalResetService.signOut].
  Future<void> logout({bool keepUnsent = false}) async {
    try {
      await _ref
          .read(localResetServiceProvider)
          .signOut(keepUnsent: keepUnsent);
    } finally {
      await _ref.read(onSessionChangedProvider)?.call();
    }
  }

  /// The Disconnect / reset confirmation's "will be lost" lines.
  Future<List<String>> pendingLossSummaries() =>
      _ref.read(localResetServiceProvider).pendingLossSummaries();

  /// Never throws: a counter that cannot be built or read is unknown.
  Future<LogoutLosses> pendingLogoutLosses() async {
    try {
      return await _ref.read(logoutLossCounterProvider).count();
    } catch (_) {
      return LogoutLosses.unknown;
    }
  }
}

/// The "Reset incomplete" dialog's sentence: never a failure's own text. The
/// steps that failed are in the session log ([_logFailedSteps]).
abstract final class ResetIncompleteNotice {
  static const generic = 'Some local data could not be cleared.';

  /// Null when nothing but stopping failed, or when the sign-in notice
  /// applies ([SignInNotSavedFailure.noticeFor]). The downloads sentence
  /// alone when every other failure is downloads the reset left outside the
  /// app's downloads folder; [generic] otherwise.
  static String? messageFor(LocalResetException? failure) {
    if (failure == null || failure.quiesceOnly) return null;
    if (SignInNotSavedFailure.noticeFor(failure) != null) return null;
    final rest = failure.failures.where((f) => f.kind != ResetFailureKind.stop);
    return rest.every((f) => f.error is DownloadsLeftByReset)
        ? downloadsLeftByResetMessage
        : generic;
  }
}

/// A held sign-in that could not be saved after its confirmed reset. Its class
/// tells it from a step of the wipe that failed.
final class SignInNotSavedFailure extends LocalResetFailure {
  SignInNotSavedFailure(Object error, StackTrace stackTrace)
    : super(SessionService, error, stackTrace);

  /// The one sentence shown when the sign-in could not be saved.
  static const message = 'Could not save the sign-in on this device.';

  /// The sentence shown instead of "Reset incomplete" when the only failure
  /// that is not a quiesce failure is a sign-in that could not be saved; null
  /// otherwise.
  static String? noticeFor(LocalResetException? failure) {
    if (failure == null || failure.quiesceOnly) return null;
    return failure.failures.every(
          (f) => f.kind == ResetFailureKind.stop || f is SignInNotSavedFailure,
        )
        ? message
        : null;
  }

  @override
  String toString() => message;
}
