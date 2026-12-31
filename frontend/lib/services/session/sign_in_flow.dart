part of '../session_service.dart';

/// What a refused sign-in or registration says.
String _refusalSentence(ApiException refusal) =>
    newAccountRefusalCodes.contains(refusal.errorCode)
    ? newAccountsClosedMessage
    : refusal.detailMessage ?? 'Could not sign in.';

/// Signing in, and the one sign-in that may be held in memory while the user
/// decides about a reset. This class is the only owner of the held sign-in:
/// the resets take it through [takeHeld], and nothing else reads or clears
/// it.
class _SignInFlow {
  _SignInFlow(this._ref, this._resetCheck);

  final Ref _ref;
  final _PendingResetCheck _resetCheck;

  /// Log in to the saved server. See [_signIn]. No username has white space,
  /// so what is around it was typed by mistake; in a password it counts.
  Future<SignInOutcome> login(String username, String password) =>
      _signIn((api) => api.login(username.trim(), password));

  /// Create an account on the saved server and sign in. The username is taken
  /// as in [login].
  Future<SignInOutcome> register(String username, String password) =>
      _signIn((api) => api.register(username.trim(), password));

  /// The sign-in awaiting the user's confirmed reset (a user switch or a
  /// different server). Memory only: never persisted until the reset
  /// succeeds.
  _HeldSignIn? _pendingSignIn;

  /// The URL the held sign-in was made on; null when nothing is held.
  String? get heldUrl => _pendingSignIn?.url;

  /// Hands the held sign-in over and forgets it, in one step. Null when
  /// nothing is held.
  _HeldSignIn? takeHeld() {
    final held = _pendingSignIn;
    _pendingSignIn = null;
    return held;
  }

  /// Set when the scope is disposed: a sign-in still running afterwards
  /// can be held by no one, so it revokes its own session.
  bool _disposed = false;

  /// The scope is being disposed: a held sign-in is never dropped unrevoked.
  /// Reads no `ref`: the held sign-in carries the client it needs.
  void revokeHeldAtDispose() {
    _disposed = true;
    final held = takeHeld();
    if (held != null) unawaited(revokeSignIn(held));
  }

  /// The saved address as a sign-in may use it, or why there is none.
  Future<({String? url, String failure})> _signInAddress() async {
    final prefs = await _ref.read(sharedPreferencesProvider.future);
    final saved = prefs.getString(SessionService.serverUrlKey);
    if (saved == null) {
      return (
        url: null,
        failure: 'No server is set. Enter the server address.',
      );
    }
    return (
      url: _usableAddresses(_ref, saved).firstOrNull,
      failure: httpsRequiredMessage,
    );
  }

  /// The shared login/register flow, in this order: the saved URL,
  /// any pending reset finished first, authentication through the unhooked
  /// client, then the (instance, user) pair compared with the binding row
  /// BEFORE the credentials are stored or any scope uses them.
  ///
  /// - no row, or the same pair: store, bind with both IDs, rebuild;
  /// - the same instance, another (or an unknown) user: held,
  ///   [SignInNeedsUserSwitch];
  /// - a different or an unknown instance: held, [SignInDifferentServer].
  Future<SignInOutcome> _signIn(
    Future<AuthSession> Function(AuthApi api) authenticate,
  ) async {
    // A sign-in still held from an earlier attempt is revoked and dropped.
    await cancelPendingSignIn();
    final (:url, :failure) = await _signInAddress();
    if (url == null) return SignInFailed(failure);
    switch (await _resetCheck.completePendingReset()) {
      case _PendingResetFailed(:final message):
        return SignInFailed(message);
      case _PendingResetUnknown():
        return const SignInFailed(settingsUnreadableMessage);
      case null:
      case _PendingResetDone():
        break;
    }
    final AuthSession session;
    final authApi = AuthApi(_ref.read(unauthenticatedApiClientProvider)(url));
    try {
      session = await authenticate(authApi);
    } on ApiException catch (e) {
      return SignInFailed(_refusalSentence(e));
    } on FormatException {
      return const SignInFailed('The server sent an unexpected answer.');
    } catch (_) {
      return const SignInFailed('Could not reach the server.');
    }
    final held = _HeldSignIn(session, url, authApi);
    final ServerBindingRecord? row;
    try {
      row = await _ref.read(serverBindingRepositoryProvider).current();
    } catch (e) {
      // The server issued a session this device cannot use: revoke it, so it
      // does not stay valid unused; nothing was stored. Revoked first: the
      // revoke reads no `ref`.
      await revokeSignIn(held);
      developer.log(
        'Sign-in not finished: the binding row could not be read '
        '(${e.runtimeType})',
        name: 'SessionService',
      );
      _logDatabaseRefusal(_ref, e);
      // A database of another version is its own screen.
      if (isDatabaseRefusal(e)) rethrow;
      return const SignInFailed(SignInNotSavedFailure.message);
    }
    // Disposed while this sign-in ran: nothing can save or hold it now.
    if (_disposed) {
      await revokeSignIn(held);
      return const SignInFailed(SignInNotSavedFailure.message);
    }
    // The same (instance, user) pair as the binding row, or no row. Exact on
    // purpose: this decides a reset, and both ids come from the server's own
    // answers. Only the header stamp is compared leniently.
    final sameInstance = row?.instanceId == session.serverInstanceId;
    if (row == null || (sameInstance && row.userId == session.user.id)) {
      try {
        await persistSignIn(held);
      } catch (_) {
        await revokeSignIn(held);
        return const SignInFailed(SignInNotSavedFailure.message);
      }
      // The same (instance, user) pair as the binding row: records kept by a
      // log-out that kept unsent work continue under this sign-in.
      if (row != null) await takeOverKeptRecords();
      await _ref.read(onSessionChangedProvider)?.call();
      return const SignInSucceeded();
    }
    // Held in one step, with no await before it: another sign-in reaching
    // this point at the same time is replaced and revoked, never dropped.
    final replaced = _pendingSignIn;
    _pendingSignIn = held;
    if (replaced != null) await revokeSignIn(replaced);
    if (sameInstance) return SignInNeedsUserSwitch(session.user.username);
    return SignInDifferentServer(url);
  }

  /// The same-user take-over of kept upload and deletion records, best
  /// effort (idempotent).
  Future<void> takeOverKeptRecords() async {
    try {
      final row = await _ref.read(serverBindingRepositoryProvider).current();
      if (row != null) {
        await _ref.read(deadSignInRecordsProvider).takeOver(row.localBindingId);
      }
    } catch (e) {
      developer.log(
        'kept records not taken over: ${e.runtimeType}',
        name: 'SessionService',
      );
    }
  }

  /// Stores the credentials, the URL (idempotent; a reset may have wiped
  /// it) and the binding row with both IDs.
  /// Credentials go first; if a later step fails they are deleted (best
  /// effort) so a half-persisted sign-in never stays, and the error rethrows.
  /// A stored sign-in puts its server on top of [KnownServers].
  Future<void> persistSignIn(_HeldSignIn h) async {
    final knownServers = _ref.read(knownServersProvider);
    final store = _ref.read(credentialStoreProvider);
    await store.save(h.session.credentials);
    try {
      final prefs = await _ref.read(sharedPreferencesProvider.future);
      // An existing row is returned unchanged: it is this same pair.
      await _ref
          .read(serverBindingRepositoryProvider)
          .ensureBinding(
            h.url,
            userId: h.session.user.id,
            instanceId: h.session.serverInstanceId,
          );
      await prefs.setString(SessionService.serverUrlKey, h.url);
    } catch (_) {
      try {
        await store.delete();
      } catch (_) {}
      rethrow;
    }
    await knownServers.record(h.url);
  }

  /// The one revoke path, also used at dispose (so it never reads `_ref`):
  /// best effort, at most once per held sign-in. A 401 means already revoked,
  /// an outage is not retried.
  Future<void> revokeSignIn(_HeldSignIn h) async {
    if (h.revoked) return;
    h.revoked = true;
    try {
      await h.api.logout(bearerToken: h.session.credentials.sessionToken);
    } catch (_) {}
  }

  /// The user cancelled the sheet: revoke the held session (best effort),
  /// discard it, and change nothing else. A no-op when nothing is held.
  Future<void> cancelPendingSignIn() async {
    final held = _pendingSignIn;
    if (held == null) return;
    _pendingSignIn = null;
    await revokeSignIn(held);
  }
}

/// A sign-in awaiting a confirmed reset.
class _HeldSignIn {
  _HeldSignIn(this.session, this.url, this.api);
  final AuthSession session;
  final String url;

  /// The unauthenticated client the sign-in came through, kept for the revoke.
  final AuthApi api;
  bool revoked = false;
}
