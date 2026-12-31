import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/features/auth/viewmodel/auth_commands.dart';
import 'package:frontend/features/auth/viewmodel/auth_questions.dart';
import 'package:frontend/features/auth/viewmodel/auth_state.dart';
import 'package:frontend/features/auth/viewmodel/auth_surroundings.dart';
import 'package:frontend/features/auth/viewmodel/server_facts.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/known_server.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/services/account_rules.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/session/known_servers.dart';
import 'package:frontend/services/session_service.dart';
import 'package:riverpod/riverpod.dart';

export 'package:frontend/features/auth/viewmodel/auth_settings_rows.dart';
export 'package:frontend/features/auth/viewmodel/auth_surroundings.dart';

/// The session before the app is open, and what ends or blocks it. The rules
/// are those of `SessionService`; this calls them and says where they lead.
class AuthViewModel extends ViewModel<AuthState>
    with ServerFacts
    implements AuthCommands {
  /// A command, or its question, is not finished.
  bool _isBusy = false;
  String? _serverUrl;
  List<KnownServer> _knownServers = const [];

  SessionService get _service => ref.read(sessionServiceProvider);

  @override
  AuthState build() {
    ref.listen(serverBlockedProvider, (_, _) {
      if (state.isAppOpen) state = _openState();
    });
    listenSelf(_syncOnOpening);
    startServerFacts();
    unawaited(_launch());
    return const AuthStarting();
  }

  /// The first library sync of a session runs as the app opens.
  void _syncOnOpening(AuthState? previous, AuthState next) {
    final wasOpen = previous?.isAppOpen ?? false;
    if (!wasOpen && next.isAppOpen) unawaited(_service.onSessionActivated());
  }

  /// Every await comes before the first write of [state], which [build] has
  /// yet to set.
  Future<void> _launch() async {
    final SessionStart start;
    try {
      _knownServers = await ref.read(knownServersProvider).read();
      start = await _service.resumeSavedSession();
    } catch (e) {
      _logFault('Resuming the saved session failed', e);
      if (ref.mounted) state = databaseStateOf(e) ?? const AuthLaunchFailed();
      return;
    }
    if (!ref.mounted) return;
    _serverUrl = start.serverUrl;
    switch (start.kind) {
      case SessionStartKind.serverAddress:
        state = _connectState(address: start.serverUrl, error: start.error);
      case SessionStartKind.logIn:
        state = AuthSignIn(serverUrl: start.serverUrl, error: start.error);
      case SessionStartKind.credentialsUnavailable:
        state = const AuthCredentialsUnreadable();
      case SessionStartKind.resetFinished:
        state = const AuthResetting();
        await _reload();
      case SessionStartKind.online || SessionStartKind.offline:
        state = _openState();
    }
  }

  AuthConnect _connectState({
    String? address,
    String? error,
    bool isConnecting = false,
  }) => AuthConnect(
    knownServers: _knownServers,
    address: address,
    error: error,
    isConnecting: isConnecting,
    server: switch (state) {
      AuthConnect(:final server) => server,
      _ => null,
    },
  );

  AuthState _openState() {
    final reason = ref.read(serverBlockedProvider);
    return reason == ServerBlockedReason.none
        ? const AuthLive()
        : AuthBlocked(reason);
  }

  bool get _couldNotReadSession =>
      state is AuthCredentialsUnreadable || state is AuthLaunchFailed;

  void _logFault(String what, Object error) =>
      developer.log('$what: ${error.runtimeType}', name: 'AuthViewModel');

  Future<void> _oneAtATime(Future<void> Function() run) async {
    if (_isBusy) return;
    _isBusy = true;
    try {
      await run();
    } finally {
      _isBusy = false;
    }
  }

  @override
  Future<void> connect(String address) => _oneAtATime(() async {
    if (state is! AuthConnect || address.trim().isEmpty) return;
    typeAddress(address);
    state = _connectState(address: address, isConnecting: true);
    final ConnectOutcome outcome;
    try {
      outcome = await _service.connect(address);
    } catch (e) {
      _logFault('Connecting failed', e);
      if (!ref.mounted) return;
      state =
          databaseStateOf(e) ??
          _connectState(address: address, error: connectNotSavedMessage);
      return;
    }
    if (!ref.mounted) return;
    switch (outcome) {
      case ConnectSucceeded(:final url):
        _serverUrl = url;
        state = AuthSignIn(serverUrl: url, server: factsAbout(address));
      case ConnectFailed(:final message):
        state = _connectState(address: address, error: message);
      case ConnectDifferentServer(:final url):
        state = _connectState(address: address);
        await _askServerSwitch(url);
    }
  });

  @override
  Future<void> signIn(String username, String password) => _send(
    username,
    signInInputProblem(username, password),
    () => _service.login(username, password),
  );

  @override
  Future<void> register(
    String username,
    String password,
    String confirmation,
  ) => _send(
    username,
    _closedNotice ?? newAccountInputProblem(username, password, confirmation),
    () => _service.register(username, password),
  );

  String? get _closedNotice => switch (state) {
    final AuthSignIn page => page.closedNotice,
    _ => null,
  };

  /// One sign-in or registration: [problem] with the input ends it before
  /// anything is sent.
  Future<void> _send(
    String username,
    String? problem,
    Future<SignInOutcome> Function() send,
  ) => _oneAtATime(() async {
    final page = state;
    if (page is! AuthSignIn) return;
    // The server's answer about itself can arrive while this is out.
    AuthSignIn answered([String? error]) => AuthSignIn(
      serverUrl: page.serverUrl,
      username: username,
      error: error,
      isCreatingAccount: page.isCreatingAccount,
      server: (state as AuthSignIn).server,
    );
    if (problem != null) {
      state = answered(problem);
      return;
    }
    state = AuthSignIn(
      serverUrl: page.serverUrl,
      username: username,
      isCreatingAccount: page.isCreatingAccount,
      isSending: true,
      server: page.server,
    );
    final SignInOutcome outcome;
    try {
      outcome = await send();
    } catch (e) {
      _logFault('Signing in failed', e);
      if (!ref.mounted) return;
      state = databaseStateOf(e) ?? answered(signInNotFinishedMessage);
      return;
    }
    if (!ref.mounted) return;
    switch (outcome) {
      // The model has rebuilt the scope.
      case SignInSucceeded():
        state = answered();
      case SignInFailed(:final message):
        state = answered(message);
      case SignInNeedsUserSwitch(username: final other):
        state = answered();
        await _askUserSwitch(other);
      case SignInDifferentServer(:final url):
        state = answered();
        await _askServerSwitch(url);
    }
  });

  @override
  void pressCreateAccount() {
    if (_isBusy) return;
    _showSignIn(isCreatingAccount: true);
    if (state case AuthSignIn(server: null, :final serverUrl?)) {
      unawaited(askServer(serverUrl));
    }
  }

  @override
  void pressHaveAccount() => _showSignIn(isCreatingAccount: false);

  void _showSignIn({required bool isCreatingAccount}) {
    final page = state;
    if (_isBusy || page is! AuthSignIn) return;
    state = AuthSignIn(
      serverUrl: page.serverUrl,
      username: page.username,
      isCreatingAccount: isCreatingAccount,
      server: page.server,
    );
  }

  @override
  void changeServer() {
    if (_isBusy || state is! AuthSignIn) return;
    state = _connectState();
  }

  @override
  Future<void> logOut() => _oneAtATime(() async {
    if (!state.isAppOpen) return;
    final losses = await _service.pendingLogoutLosses();
    if (!ref.mounted) return;
    if (!losses.isEmpty &&
        !await _ask((answer) => logOutQuestion(losses.lines, answer))) {
      return;
    }
    await _signOut(keepUnsent: false);
  });

  @override
  Future<void> logOutKeepingUnsent() => _oneAtATime(() async {
    if (!state.isAppOpen) return;
    await _signOut(keepUnsent: true);
  });

  Future<void> _signOut({required bool keepUnsent}) async {
    state = const AuthSigningOut();
    try {
      await _service.logout(keepUnsent: keepUnsent);
    } catch (e) {
      _logFault('Sign-out did not finish cleanly', e);
    }
    // Without a rebuild of the scope this view model stays.
    if (ref.mounted) state = AuthSignIn(serverUrl: _serverUrl);
  }

  @override
  Future<void> disconnect() => _oneAtATime(() async {
    if (!state.isAppOpen) return;
    await _askDisconnect();
  });

  @override
  Future<void> reset() => _oneAtATime(() async {
    switch (state) {
      case AuthDatabaseOlder() || AuthDatabaseNewer():
        await _askDisconnect();
      case AuthBlocked(reason: ServerBlockedReason.differentServer):
        await _askBeforeReset(
          reconnectQuestion,
          _service.resetForBlockedServer,
        );
      default:
        return;
    }
  });

  Future<void> _askDisconnect() =>
      _askBeforeReset(disconnectQuestion, _service.resetLocalData);

  Future<void> _askServerSwitch(String url) => _askBeforeReset(
    (losses, answer) => serverSwitchQuestion(url, losses, answer),
    () => _service.resetForNewServer(url),
    onCancel: _service.cancelPendingSignIn,
  );

  Future<void> _askUserSwitch(String username) => _askBeforeReset(
    (losses, answer) => userSwitchQuestion(username, losses, answer),
    _service.confirmPendingSignIn,
    onCancel: _service.cancelPendingSignIn,
  );

  /// Asks [question] with what would be lost, and runs [reset] on its confirm.
  Future<void> _askBeforeReset(
    ConfirmPrompt Function(List<String> losses, PromptAnswer answer) question,
    Future<LocalResetException?> Function() reset, {
    Future<void> Function()? onCancel,
  }) async {
    final losses = await _service.pendingLossSummaries();
    if (!ref.mounted) return;
    if (await _ask((answer) => question(losses, answer))) {
      await _reset(reset);
    } else {
      await onCancel?.call();
    }
  }

  /// Whether the user confirmed the prompt that [question] builds.
  Future<bool> _ask(ConfirmPrompt Function(PromptAnswer answer) question) =>
      askPrompt(ref.read(promptCommandsProvider), question);

  Future<void> _reset(Future<LocalResetException?> Function() reset) async {
    if (!ref.mounted) return;
    state = const AuthResetting();
    LocalResetException? failure;
    try {
      failure = await reset();
    } catch (e, st) {
      // Nothing may be assumed wiped.
      failure = LocalResetException([LocalResetFailure(SessionService, e, st)]);
    }
    if (!ref.mounted) return;
    final notSaved = SignInNotSavedFailure.noticeFor(failure);
    final message = notSaved ?? ResetIncompleteNotice.messageFor(failure);
    if (message != null) {
      state = AuthResetIncomplete(
        title: notSaved != null ? 'Sign-in not saved' : 'Reset incomplete',
        message: message,
      );
      return;
    }
    if (failure != null) {
      developer.log(
        'Reset completed; quiesce issues: $failure',
        name: 'AuthViewModel',
      );
    }
    await _reload();
  }

  /// Ends a finished reset: the model rebuilds the scope, or this view model
  /// goes back to connecting.
  Future<void> _reload() async {
    await _service.reloadSession();
    if (ref.mounted) state = _connectState();
  }

  @override
  Future<void> tryAgain() => _oneAtATime(() async {
    if (_couldNotReadSession) await _service.reloadSession();
  });

  @override
  Future<void> logInAgain() => _oneAtATime(() async {
    if (!_couldNotReadSession) return;
    await _service.forgetStoredSignIn();
    if (ref.mounted) state = AuthSignIn(serverUrl: _serverUrl);
  });

  @override
  Future<void> acknowledgeReset() => _oneAtATime(() async {
    if (state is! AuthResetIncomplete) return;
    state = const AuthResetting();
    await _reload();
  });
}

final authStateProvider = NotifierProvider<AuthViewModel, AuthState>(
  AuthViewModel.new,
);

final authCommandsProvider = Provider<AuthCommands>(
  (ref) => ref.watch(authStateProvider.notifier),
);
