import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/auth.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/models/app/server_answer.dart';
import 'package:frontend/models/server_blocked_reason.dart';

import '../../../helpers/page_smoke.dart';
import 'auth_stage.dart';

void main() {
  testWidgets(
    'the pages before the app is open hold in each state, at every width and '
    'size of text',
    (tester) => smokePage<AuthState>(
      tester,
      page: const AuthPages(),
      states: _states,
      statusOf: null,
      moreWidths: const [320, 600, 834, 1000],
      overridesFor: heldAuth,
    ),
  );
}

const _server = 'https://music.example.net/a/long/path/of/a/server/behind';
const _long =
    'Could not reach the server, and this sentence goes on for long '
    'enough to wrap on every width that there is.';
const _facts = ServerAnswered(Duration(milliseconds: 38), signupEnabled: true);

final _states = <String, AuthState>{
  'starting': const AuthStarting(),
  'first start': AuthConnect(knownServers: const []),
  'refused, with servers and facts': AuthConnect(
    knownServers: twoServers,
    address: _server,
    error: _long,
    server: _facts,
  ),
  'connecting': AuthConnect(
    knownServers: twoServers,
    address: _server,
    isConnecting: true,
  ),
  'sign in': const AuthSignIn(serverUrl: _server, error: _long),
  'sign in, server unknown': const AuthSignIn(isSending: true),
  'create account': const AuthSignIn(
    serverUrl: _server,
    isCreatingAccount: true,
    error: _long,
  ),
  'no new accounts': const AuthSignIn(
    serverUrl: _server,
    isCreatingAccount: true,
    server: ServerAnswered(Duration.zero, signupEnabled: false),
  ),
  'sign-in unreadable': const AuthCredentialsUnreadable(),
  'launch failed': const AuthLaunchFailed(),
  'older data': const AuthDatabaseOlder(),
  'newer data': const AuthDatabaseNewer(),
  'resetting': const AuthResetting(),
  'signing out': const AuthSigningOut(),
  'reset incomplete': const AuthResetIncomplete(
    title: 'Reset incomplete',
    message: _long,
  ),
  'live': const AuthLive(),
  'blocked, signed out': const AuthBlocked(ServerBlockedReason.signedOut),
  'blocked, different server': const AuthBlocked(
    ServerBlockedReason.differentServer,
  ),
};
