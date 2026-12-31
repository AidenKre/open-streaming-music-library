import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/services/session_service.dart';

enum SessionPhase {
  starting,
  serverAddress,

  /// Log in to the saved server.
  logIn,

  /// Create an account on the saved server.
  createAccount,

  /// The stored sign-in or the database could not be read: retry, not Log in.
  credentialsUnavailable,

  /// Log out is running (quiesce and a best-effort revoke can take seconds).
  signingOut,
  live,
  resetting,
  resetComplete,
}

/// What the old pages ask of the session, which the auth view model holds. A
/// command that needs a confirmation asks it itself.
abstract interface class SessionControls {
  SessionPhase get phase;

  /// Why the open session's network work waits.
  ServerBlockedReason get serverBlocked;

  /// Wipes everything on this device and returns to connecting.
  Future<void> disconnect();

  /// Wipes everything but the saved address and binds to the server there.
  Future<void> resetBlockedServer();

  /// Retries a failed library sync.
  Future<void> retryLibrarySync();

  /// Signs out, keeping every local store. Unsent work of this sign-in is
  /// dropped, after a confirmation.
  Future<void> logout();

  /// Signs out as [logout] does, keeping the unsent work for the next sign-in.
  Future<void> logOutKeepingUnsent();
}

final sessionControlsProvider = Provider<SessionControls>(
  (ref) => _OverAuth(
    ref.watch(authStateProvider),
    ref.watch(authCommandsProvider),
    ref.watch(sessionServiceProvider),
  ),
);

class _OverAuth implements SessionControls {
  _OverAuth(this._state, this._auth, this._service);

  final AuthState _state;
  final AuthCommands _auth;
  final SessionService _service;

  @override
  SessionPhase get phase => switch (_state) {
    AuthStarting() => .starting,
    AuthConnect() => .serverAddress,
    AuthSignIn(isCreatingAccount: true) => .createAccount,
    AuthSignIn() => .logIn,
    AuthCredentialsUnreadable() ||
    AuthLaunchFailed() ||
    AuthDatabaseOlder() ||
    AuthDatabaseNewer() => .credentialsUnavailable,
    AuthSigningOut() => .signingOut,
    AuthResetting() => .resetting,
    AuthResetIncomplete() => .resetComplete,
    AuthLive() || AuthBlocked() => .live,
  };

  @override
  ServerBlockedReason get serverBlocked => switch (_state) {
    AuthBlocked(:final reason) => reason,
    AuthStarting() ||
    AuthConnect() ||
    AuthSignIn() ||
    AuthCredentialsUnreadable() ||
    AuthLaunchFailed() ||
    AuthDatabaseOlder() ||
    AuthDatabaseNewer() ||
    AuthSigningOut() ||
    AuthResetting() ||
    AuthResetIncomplete() ||
    AuthLive() => .none,
  };

  @override
  Future<void> disconnect() => _auth.disconnect();

  @override
  Future<void> resetBlockedServer() => _auth.reset();

  @override
  Future<void> retryLibrarySync() => _service.syncLibrary();

  @override
  Future<void> logout() => _auth.logOut();

  @override
  Future<void> logOutKeepingUnsent() => _auth.logOutKeepingUnsent();
}
