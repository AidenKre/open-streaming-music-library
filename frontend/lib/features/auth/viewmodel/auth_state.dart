import 'package:frontend/database/database.dart' show databaseVersionRefusalIn;
import 'package:frontend/models/app/known_server.dart';
import 'package:frontend/models/app/server_answer.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/services/session/session_outcomes.dart';

/// What stands between the user and the app, or that the app is open.
sealed class AuthState extends ValueEqual {
  const AuthState();

  /// Whether the signed-in app is shown.
  bool get isAppOpen => switch (this) {
    AuthLive() || AuthBlocked() => true,
    AuthStarting() ||
    AuthConnect() ||
    AuthSignIn() ||
    AuthCredentialsUnreadable() ||
    AuthLaunchFailed() ||
    AuthDatabaseOlder() ||
    AuthDatabaseNewer() ||
    AuthResetting() ||
    AuthSigningOut() ||
    AuthResetIncomplete() => false,
  };

  @override
  List<Object?> get fields => const [];
}

/// The saved session is being read.
final class AuthStarting extends AuthState {
  const AuthStarting();
}

/// No server is chosen, or the chosen one could not be used.
final class AuthConnect extends AuthState {
  AuthConnect({
    required List<KnownServer> knownServers,
    this.address,
    this.error,
    this.isConnecting = false,
    this.server,
  }) : knownServers = List.unmodifiable(knownServers);

  /// The servers signed in to before, newest first.
  final List<KnownServer> knownServers;

  /// The address that was sent or refused, to stand in the field; null before
  /// any.
  final String? address;

  /// Why [address] was not used.
  final String? error;
  final bool isConnecting;

  /// What the server at the address in the field answered; null while that is
  /// not known, also when it did not answer.
  final ServerAnswered? server;

  AuthConnect withServer(ServerAnswered? server) => AuthConnect(
    knownServers: knownServers,
    address: address,
    error: error,
    isConnecting: isConnecting,
    server: server,
  );

  @override
  List<Object?> get fields => [
    knownServers,
    address,
    error,
    isConnecting,
    server,
  ];
}

/// Signing in to the chosen server, or creating an account on it.
final class AuthSignIn extends AuthState {
  const AuthSignIn({
    this.serverUrl,
    this.username = '',
    this.error,
    this.isCreatingAccount = false,
    this.isSending = false,
    this.server,
  });

  /// Null when not known here.
  final String? serverUrl;

  /// The name that was last sent or refused.
  final String username;
  final String? error;
  final bool isCreatingAccount;
  final bool isSending;

  /// What the server answered about itself; null while that is not known.
  final ServerAnswered? server;

  /// What Create account says in place of its form; null where it keeps it.
  String? get closedNotice =>
      server?.signupEnabled == false ? newAccountsClosedMessage : null;

  AuthSignIn withServer(ServerAnswered? server) => AuthSignIn(
    serverUrl: serverUrl,
    username: username,
    error: error,
    isCreatingAccount: isCreatingAccount,
    isSending: isSending,
    server: server,
  );

  @override
  List<Object?> get fields => [
    serverUrl,
    username,
    error,
    isCreatingAccount,
    isSending,
    server,
  ];
}

/// A sign-in is stored on this device and cannot be read.
final class AuthCredentialsUnreadable extends AuthState {
  const AuthCredentialsUnreadable();
}

/// The launch itself failed, so whether a sign-in is stored is not known.
final class AuthLaunchFailed extends AuthState {
  const AuthLaunchFailed();
}

/// The database on this device was made by an older build of the app, and only
/// a reset opens the app again.
final class AuthDatabaseOlder extends AuthState {
  const AuthDatabaseOlder();
}

/// The database on this device was made by a newer build of the app, which
/// installing the newest version opens again.
final class AuthDatabaseNewer extends AuthState {
  const AuthDatabaseNewer();
}

final class AuthResetting extends AuthState {
  const AuthResetting();
}

final class AuthSigningOut extends AuthState {
  const AuthSigningOut();
}

/// A reset did only part of its work; the user has to read it.
final class AuthResetIncomplete extends AuthState {
  const AuthResetIncomplete({required this.title, required this.message});

  final String title;
  final String message;

  @override
  List<Object?> get fields => [title, message];
}

/// The app is open.
final class AuthLive extends AuthState {
  const AuthLive();
}

/// The app is open, and its network work waits for one of [answers].
final class AuthBlocked extends AuthState {
  const AuthBlocked(this.reason);

  final ServerBlockedReason reason;

  /// The ways out, the first one first.
  List<BlockedAnswer> get answers => switch (reason) {
    ServerBlockedReason.none => const [],
    ServerBlockedReason.signedOut => const [BlockedAnswer.logIn],
    ServerBlockedReason.differentServer => const [
      BlockedAnswer.resetAndReconnect,
      BlockedAnswer.disconnect,
    ],
  };

  @override
  List<Object?> get fields => [reason];
}

enum BlockedAnswer {
  /// `AuthCommands.logOutKeepingUnsent`.
  logIn,

  /// `AuthCommands.reset`.
  resetAndReconnect,

  /// `AuthCommands.disconnect`.
  disconnect,
}

/// The state for [error] where it is the refusal of the database, which another
/// version of the app made; else null.
AuthState? databaseStateOf(Object error) {
  final refusal = databaseVersionRefusalIn(error);
  if (refusal == null) return null;
  return refusal.found > refusal.expected
      ? const AuthDatabaseNewer()
      : const AuthDatabaseOlder();
}
