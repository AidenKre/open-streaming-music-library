import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:riverpod/riverpod.dart';

/// Why an action that needs the server is off in offline mode.
const unavailableOfflineMessage = 'Unavailable while offline';

/// Why an action that needs the server is off while the app is online but the
/// server could not be checked.
const unavailableUntilServerAnswersMessage =
    'Unavailable until the server answers';

/// Global "local-only mode" flag.
///
/// `true` means: *the backend cannot currently be used for normal app work*,
/// so the UI shows downloaded content only, disables network-only actions,
/// and pauses sync/downloads/queue-warmup.
///
/// Entered on a request transport failure (via [ApiClient.onNetworkFailure])
/// or on a startup health-check failure for a saved server URL. It is exited
/// by a passing `/` health check — never by an arbitrary HTTP response, since
/// a 4xx/5xx proves the server is reachable but not that it is healthy enough
/// to resume normal work — or explicitly via [OfflineModeNotifier.exitOffline]
/// on disconnect. While offline we poll the health endpoint every
/// [_pollInterval] so recovery is detected without user input.
final offlineModeProvider = NotifierProvider<OfflineModeNotifier, bool>(
  OfflineModeNotifier.new,
);

class OfflineModeNotifier extends Notifier<bool> {
  /// Health-poll cadence while offline. Mutable so tests can run fast and
  /// deterministically; production always uses 5s.
  @visibleForTesting
  static Duration pollInterval = const Duration(seconds: 5);

  Timer? _pollTimer;
  bool _pollInFlight = false;

  /// Bumped when polling is cancelled or offline mode is left: a health
  /// check already in flight is then dropped instead of flipping the state.
  int _pollGeneration = 0;

  /// Whether health polling is scheduled (tests assert a blocked session
  /// never polls).
  @visibleForTesting
  bool get isPolling => _pollTimer?.isActive ?? false;
  bool _disposed = false;

  @override
  bool build() {
    ref.onDispose(() {
      _disposed = true;
      _pollTimer?.cancel();
      _pollTimer = null;
    });
    return false;
  }

  /// Enter local-only mode. Called by the [ApiClient] transport-failure hook,
  /// by the download manager on a mid-stream network failure, and by the
  /// startup gate when a saved server URL is unreachable. By default a no-op
  /// if already offline; exit then happens only via [_poll] on a passing
  /// health check. With `poll: false` (a blocked session: a different server
  /// or a 401, used by the two blocked callers in the session service) no
  /// poll is scheduled, and any scheduled or in-flight poll is stopped even
  /// when already offline, so no health check can bring the app back online.
  void enterOffline({bool poll = true}) {
    if (!state) {
      state = true;
      if (poll) _scheduleNextPoll();
    }
    if (!poll) cancelOfflinePolling();
  }

  /// Leave local-only mode and stop health polling. Unlike the [_poll]-driven
  /// exit, this is an explicit lifecycle call: used on disconnect, when there
  /// is no trusted server URL left to poll. Safe to call when already online.
  void exitOffline() {
    _pollGeneration++;
    _pollTimer?.cancel();
    _pollTimer = null;
    if (state) state = false;
  }

  /// Cancel the recovery poll without changing the public offline flag.
  ///
  /// Used during a local reset, where the app is tearing down the server URL,
  /// downloads, prefs, and DB. In that context any `true → false` transition
  /// of [offlineModeProvider] would mislead app-level recovery listeners into
  /// kicking off sync / resume-downloads against state that is mid-wipe. The
  /// reset still nukes the underlying notifier when the provider scope is
  /// rebuilt, so we only need to stop polling here.
  void cancelOfflinePolling() {
    _pollGeneration++;
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void _scheduleNextPoll() {
    _pollTimer?.cancel();
    _pollTimer = Timer(pollInterval, _poll);
  }

  /// One health poll. Self-reschedules: the next poll is queued only after
  /// this one finishes, so polls can never overlap or stack up. The
  /// [_pollInFlight] guard is belt-and-suspenders against re-entrancy.
  Future<void> _poll() async {
    if (_disposed || !state) return;
    if (_pollInFlight) {
      // An older check still hangs: keep this generation's chain going.
      _scheduleNextPoll();
      return;
    }
    _pollInFlight = true;
    final generation = _pollGeneration;
    var recovered = false;
    try {
      // Single attempt — polling is itself the retry loop.
      final result = await ref
          .read(publicApiClientProvider)
          .healthCheck(retry: false);
      recovered = result.isOk;
    } finally {
      _pollInFlight = false;
    }
    if (_disposed || generation != _pollGeneration) return;
    if (recovered) {
      state = false;
      _pollTimer?.cancel();
      _pollTimer = null;
    } else if (state) {
      _scheduleNextPoll();
    }
  }
}
