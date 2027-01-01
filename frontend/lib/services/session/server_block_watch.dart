part of '../session_service.dart';

/// What the binding gate says about the live session's connection: ready
/// (the first verdict), blocked by a different server, or signed out by a
/// 401. Every use the session makes of the gate is in this class, and so is
/// the blocked reason: no other part writes it.
class _ServerBlockWatch {
  _ServerBlockWatch(this._ref);

  final Ref _ref;
  final _serverBlocked = ValueNotifier<ServerBlockedReason>(
    ServerBlockedReason.none,
  );

  /// A 401 that did not sign this session out: work it parked resumes at
  /// the next verified contact.
  bool _parkedBy401 = false;
  StreamSubscription<BindingGateState>? _gateWatch;

  /// Why the session is blocked; [ServerBlockedReason.none] when it is not.
  ValueListenable<ServerBlockedReason> get serverBlocked => _serverBlocked;

  /// The scope is being disposed.
  void dispose() {
    unawaited(_gateWatch?.cancel());
    _serverBlocked.dispose();
  }

  /// A session is live with its offline state decided: playback may now
  /// restore the saved queue (the session-ready signal).
  void markReady() => _ref.read(sessionReadinessProvider).markReady();

  /// Starts verifying a connection to [url] and returns the first state
  /// matching [isVerdict], or null if the gate closes first.
  Future<BindingGateState?> _connectionVerdict(
    String url,
    bool Function(BindingGateState) isVerdict, {
    bool reportOffline = true,
  }) async {
    final gate = _ref.read(serverBindingGateProvider);
    // Subscribe before starting so the verdict can't be missed.
    final verdict = gate.states
        .firstWhere(isVerdict)
        .then<BindingGateState?>((s) => s, onError: (Object _) => null);
    unawaited(gate.startConnection(url, reportOffline: reportOffline));
    return verdict;
  }

  /// Online start: ready once the binding gate has a verdict (a different
  /// server blocks, see [watchServerBlock]; local playback keeps working),
  /// or once the session went offline while waiting (an offline restore
  /// needs no binding). A server that answers but can't be verified keeps
  /// network-backed playback waiting.
  Future<void> verifyThenMarkReady(String url) async {
    final wentOffline = Completer<bool>();
    final offlineWatch = _ref.listen<bool>(offlineModeProvider, (_, offline) {
      if (offline && !wentOffline.isCompleted) wentOffline.complete(true);
    });
    try {
      final verdict = _connectionVerdict(
        url,
        (s) => s is BindingVerified || s is BindingDifferentServer,
      );
      final ready = await Future.any<bool>([
        verdict.then((v) => v != null),
        wentOffline.future,
      ]);
      if (ready) markReady();
    } finally {
      offlineWatch.close();
    }
  }

  /// The one place "blocked: different server" is decided, for a live
  /// session's every connection (launch, networkRecovered, appResume). A
  /// different server blocks: offline, with health polling cancelled so the
  /// healthy server can't flip it back online. The bound server answering
  /// again clears it. Subscribed once, before the session's first connection
  /// starts.
  void watchServerBlock() {
    if (_gateWatch != null) return;
    _gateWatch = _ref.read(serverBindingGateProvider).states.listen((state) {
      switch (state) {
        case BindingDifferentServer():
          _blockFor(ServerBlockedReason.differentServer);
        case BindingSignedOut():
          // Memory only (stored credentials stay). The gate says nothing more
          // after this: only a scope rebuild clears it.
          _blockFor(ServerBlockedReason.signedOut);
        case BindingVerified():
          _boundServerAnswered();
        case BindingIdle() ||
            BindingNoSession() ||
            BindingVerifying() ||
            BindingUnverified():
          break;
      }
    });
  }

  /// Offline with polling stopped, so a healthy server can't flip it back.
  void _blockFor(ServerBlockedReason reason) {
    _serverBlocked.value = reason;
    _ref.read(offlineModeProvider.notifier).enterOffline(poll: false);
  }

  /// Clears a different-server block, and resumes in this scope, with the same
  /// sign-in, the work that block or a 401 parked.
  void _boundServerAnswered() {
    final wasDifferent =
        _serverBlocked.value == ServerBlockedReason.differentServer;
    final resume = wasDifferent || _parkedBy401;
    _parkedBy401 = false;
    if (wasDifferent) {
      _serverBlocked.value = ServerBlockedReason.none;
      _ref.read(offlineModeProvider.notifier).exitOffline();
    }
    if (resume) {
      unawaited(
        _ref
            .read(recoveryServiceProvider)
            .runFor(RecoveryTrigger.boundServerBack),
      );
    }
  }

  /// The authenticated client got a 401; [servedBy] is the answer's
  /// server stamp. The binding gate withholds the token at once and
  /// decides who sent it ([ServerBindingGate.checkAfterUnauthorized]): the
  /// bound server means signed out, another server the different-server
  /// block, both through [watchServerBlock]. Idempotent.
  /// [SessionService.onUnauthorized] checks first that the scope is not
  /// disposed.
  void onUnauthorized(String? servedBy) {
    if (_serverBlocked.value == ServerBlockedReason.signedOut) return;
    watchServerBlock();
    _parkedBy401 = true;
    _ref
        .read(serverBindingGateProvider)
        .checkAfterUnauthorized(
          _ref.read(apiClientProvider).baseUrl,
          servedBy: servedBy,
        );
  }
}
