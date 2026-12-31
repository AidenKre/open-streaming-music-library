part of '../session_service.dart';

/// The manual connect: which entered server address may be saved. No state
/// of its own.
class _ManualConnect {
  _ManualConnect(this._ref, this._resetCheck, this._signInFlow);

  final Ref _ref;
  final _PendingResetCheck _resetCheck;
  final _SignInFlow _signInFlow;

  /// The server-address screen's sentences when the address cannot be used
  /// (fixed sentences; the detail goes to the session log).
  static const _unreachable = 'Could not reach the server.';
  static const _noMusicServer =
      'No music server answered at this address. '
      'Check the address and the port.';

  void _log(String line) => _ref.read(sessionEventLogProvider)(line);

  /// Manual connect: an entered host is not trusted
  /// yet, so it is saved only after a passing health check and an identity
  /// probe through the unauthenticated client. The server must report
  /// `server.instance_id` and `auth.version == 1` (a pre-accounts server is
  /// rejected). The binding gate is not run and no row is created: a kept
  /// binding is compared by server instance only. A different instance than
  /// the bound one changes nothing: the user decides whether to reset
  /// ([ConnectDifferentServer]). Success saves the URL and routes to Log in
  /// ([ConnectSucceeded.url]); the session itself starts after login.
  ///
  /// [typed] without a scheme is asked under https, then http. The URL of
  /// every outcome is the one that answered, after its redirects. An address
  /// this platform may not use is never asked.
  Future<ConnectOutcome> connect(String typed) async {
    final usable = _usableAddresses(_ref, typed);
    if (usable.isEmpty && addressesToAsk(typed).isNotEmpty) {
      return const ConnectFailed(httpsRequiredMessage);
    }
    // A held sign-in belongs to the old server choice: revoke and drop it.
    await _signInFlow.cancelPendingSignIn();
    // A reset the launch could not finish blocks every login until its
    // wipe succeeds: no server may adopt the old store.
    switch (await _resetCheck.completePendingReset()) {
      case _PendingResetFailed(:final message):
        return ConnectFailed(message);
      case _PendingResetUnknown():
        return const ConnectFailed(settingsUnreadableMessage);
      case null:
      case _PendingResetDone():
        break;
    }
    final outcome = await _atFirstAnswering<ConnectOutcome>(_ref, usable, (
      api,
      redirects,
    ) async {
      final result = await api.healthCheck(retry: false);
      if (redirects.refusedTarget case final target?) {
        _log('Connect failed: reason=redirect_not_followed');
        return ConnectFailed(
          'This address passes on to another one: ${serverAddressOf(target)}. '
          'If that is your server, enter it instead.',
        );
      }
      if (result.status == HealthStatus.unreachable) return null;
      if (result.status != HealthStatus.ok) {
        _log(
          'Connect failed: reason=not_a_music_server '
          'status=${result.statusCode ?? 'unknown'}',
        );
        return const ConnectFailed(_noMusicServer);
      }
      return _saveAfterIdentity(serverAddressOf(redirects.answeredAt));
    });
    return outcome ?? _serverUnreachable();
  }

  /// The transport's own text (a socket error) goes to no screen.
  ConnectFailed _serverUnreachable() {
    _log('Connect failed: reason=unreachable');
    return const ConnectFailed(_unreachable);
  }

  /// The identity probe of the healthy server at [url], and the save.
  Future<ConnectOutcome> _saveAfterIdentity(String url) async {
    late final SameHostRedirects redirects;
    final api = _ref
        .read(unauthenticatedApiClientProvider)(url)
        .withTransport((inner) => redirects = SameHostRedirects(inner));
    final ServerIdentity identity;
    try {
      identity = await readServerIdentity(_ref, api, reportOffline: false);
    } catch (e) {
      // A redirect that is not followed is an answer, though it reaches here
      // as a network failure.
      if (e is NetworkException && redirects.refusedTarget == null) {
        return _serverUnreachable();
      }
      final status = e is ApiException ? ' status=${e.statusCode}' : '';
      _log(
        'Connect failed: reason=identity_unreadable '
        'error=${e.runtimeType}$status',
      );
      return const ConnectFailed(_noMusicServer);
    }
    if (identity.instanceId == null) {
      return const ConnectFailed("The server did not report an identity.");
    }
    final authVersion = identity.authVersion;
    if (authVersion == null) {
      return const ConnectFailed(
        'This server is too old for this app: it does not support accounts. '
        'Update the server first.',
      );
    }
    if (authVersion != 1) {
      return ConnectFailed(
        'This server uses an unsupported sign-in version ($authVersion). '
        'Update the app.',
      );
    }
    final bound = (await _ref.read(serverBindingRepositoryProvider).current())
        ?.instanceId;
    // Exact on purpose: this decides a reset, and both ids come from
    // the server's own answers. Only the header stamp is compared leniently.
    if (bound != null && bound != identity.instanceId) {
      return ConnectDifferentServer(url);
    }
    final prefs = await _ref.read(sharedPreferencesProvider.future);
    await prefs.setString(SessionService.serverUrlKey, url);
    // A prior disconnect-while-offline can leave offline mode armed; clear
    // it so the app doesn't open behind the offline banner.
    _ref.read(offlineModeProvider.notifier).exitOffline();
    return ConnectSucceeded(url);
  }
}
