import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart' show DatabaseVersionRefused;
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/models/app/known_server.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/session_readiness.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/ui/session_controller.dart' show SessionPhase;

import '../../helpers/fake_session_service.dart';
import '../../helpers/shown_states.dart';
import '../../helpers/test_container.dart';
import 'auth_harness.dart';

void main() {
  setUp(storedPreferences);
  _phaseTests();
  _launchTests();
  _unreadableTests();
  _databaseTests();
}

/// How the view model is brought to what the old gate showed as [phase].
Future<AuthState> _stateFor(SessionPhase phase) async {
  switch (phase) {
    case SessionPhase.starting:
      final container = testContainer(
        overrides: [
          sessionServiceProvider.overrideWithValue(FakeSessionService()),
        ],
      );
      final state = container.read(authStateProvider);
      await launched(container);
      return state;
    case SessionPhase.serverAddress:
      return (await AuthHarness.launch()).state;
    case SessionPhase.logIn:
      return (await AuthHarness.signedOut()).state;
    case SessionPhase.createAccount:
      final auth = await AuthHarness.signedOut();
      auth.commands.pressCreateAccount();
      return auth.state;
    case SessionPhase.credentialsUnavailable:
      return (await AuthHarness.launch(
        kind: SessionStartKind.credentialsUnavailable,
      )).state;
    case SessionPhase.signingOut:
      final auth = await AuthHarness.live();
      auth.service.logoutGate = Completer<void>();
      final done = auth.commands.logOutKeepingUnsent();
      final state = auth.state;
      auth.service.logoutGate!.complete();
      await done;
      return state;
    case SessionPhase.live:
      return (await AuthHarness.live()).state;
    case SessionPhase.resetting:
      final auth = await AuthHarness.live();
      auth.service.resetGate = Completer<void>();
      final done = auth.commands.disconnect();
      auth.confirm(await auth.question());
      final state = await auth.container.shows(
        authStateProvider,
        (s) => s is! AuthLive,
      );
      auth.service.resetGate!.complete();
      await done;
      return state;
    case SessionPhase.resetComplete:
      final auth = await AuthHarness.live();
      auth.service.resetFailure = LocalResetException([
        LocalResetFailure(int, StateError('wipe'), StackTrace.empty),
      ]);
      final done = auth.commands.disconnect();
      auth.confirm(await auth.question());
      await done;
      return auth.state;
  }
}

void _phaseTests() {
  test('every phase of the old gate has its state', () async {
    final expected = <SessionPhase, Matcher>{
      SessionPhase.starting: isA<AuthStarting>(),
      SessionPhase.serverAddress: isA<AuthConnect>(),
      SessionPhase.logIn: isA<AuthSignIn>().having(
        (s) => s.isCreatingAccount,
        'isCreatingAccount',
        isFalse,
      ),
      SessionPhase.createAccount: isA<AuthSignIn>().having(
        (s) => s.isCreatingAccount,
        'isCreatingAccount',
        isTrue,
      ),
      SessionPhase.credentialsUnavailable: isA<AuthCredentialsUnreadable>(),
      SessionPhase.signingOut: isA<AuthSigningOut>(),
      SessionPhase.live: isA<AuthLive>(),
      SessionPhase.resetting: isA<AuthResetting>(),
      SessionPhase.resetComplete: isA<AuthResetIncomplete>(),
    };
    for (final phase in SessionPhase.values) {
      expect(await _stateFor(phase), expected[phase], reason: phase.name);
    }
  });
}

void _launchTests() {
  group('launch', () {
    test('a saved address without a sign-in opens signing in, with the '
        'launch notice', () async {
      final auth = await AuthHarness.launch(
        kind: SessionStartKind.logIn,
        serverUrl: 'https://s',
        error: 'You have been logged out.',
      );
      expect(
        auth.state,
        const AuthSignIn(
          serverUrl: 'https://s',
          error: 'You have been logged out.',
        ),
      );
    });

    test('a refused saved server opens connecting, with the servers signed '
        'in to before, newest first', () async {
      storedPreferences({
        'knownServers': jsonEncode([
          {'address': 'https://z', 'signedInAtUtcMs': 2000},
          {'address': 'https://a', 'signedInAtUtcMs': 1000},
        ]),
      });
      final auth = await AuthHarness.launch(error: 'rejected');
      const known = [
        KnownServer('https://z', signedInAtUtcMs: 2000),
        KnownServer('https://a', signedInAtUtcMs: 1000),
      ];
      expect(auth.state, AuthConnect(knownServers: known, error: 'rejected'));
    });

    test('a finished interrupted reset reloads the session and opens '
        'connecting', () async {
      final auth = await AuthHarness.launch(
        kind: SessionStartKind.resetFinished,
      );
      expect(auth.state, isA<AuthConnect>());
      expect(auth.service.reloads, 1);
    });

    test('a resumed offline session is live, without marking the session '
        'ready, and is launched once', () async {
      final auth = await AuthHarness.launch(kind: SessionStartKind.offline);
      auth.container.read(authCommandsProvider);
      expect(auth.state, isA<AuthLive>());
      expect(auth.container.read(sessionReadinessProvider).isReady, isFalse);
      expect(auth.service.starts, 1);
    });
  });
}

void _unreadableTests() {
  group('what cannot be read', () {
    test('a launch fault is not an unreadable sign-in', () async {
      final auth = await AuthHarness.launch(
        startError: StateError('prefs unreadable'),
      );
      expect(auth.state, isA<AuthLaunchFailed>());
    });

    test('Try again reloads the session from both screens', () async {
      final failed = await AuthHarness.launch(startError: StateError('x'));
      await failed.commands.tryAgain();
      final unreadable = await AuthHarness.launch(
        kind: SessionStartKind.credentialsUnavailable,
      );
      await unreadable.commands.tryAgain();
      expect([failed.service.reloads, unreadable.service.reloads], [1, 1]);
    });

    test(
      'Log in again drops the stored sign-in and opens signing in',
      () async {
        final auth = await AuthHarness.launch(
          kind: SessionStartKind.credentialsUnavailable,
          serverUrl: 'https://s',
        );
        await auth.commands.logInAgain();
        expect(auth.service.calls, ['forgetStoredSignIn']);
        expect(auth.state, const AuthSignIn(serverUrl: 'https://s'));
      },
    );
  });
}

void _databaseTests() {
  group('a database of another version', () {
    final newer = DatabaseVersionRefused(8, 3);
    final older = DatabaseVersionRefused(2, 3);

    test('at launch: a newer and an older build give two states', () async {
      final fromNewer = await AuthHarness.launch(startError: newer);
      final fromOlder = await AuthHarness.launch(startError: older);
      expect(fromNewer.state, isA<AuthDatabaseNewer>());
      expect(fromOlder.state, isA<AuthDatabaseOlder>());
    });

    test('at connect', () async {
      final auth = await AuthHarness.launch();
      auth.service.connectThrows = older;
      await auth.commands.connect('https://x');
      expect(auth.state, isA<AuthDatabaseOlder>());
    });

    test('at sign-in', () async {
      final auth = await AuthHarness.signedOut();
      auth.service.signInThrows = newer;
      await auth.commands.signIn('sam', 'secret-pw');
      expect(auth.state, isA<AuthDatabaseNewer>());
    });

    test('Reset asks as Disconnect does, then resets and leads to '
        'connecting', () async {
      final auth = await AuthHarness.launch(startError: older);
      final done = auth.commands.reset();
      final question = await auth.question();
      expect(question.title, 'Reset and disconnect?');
      auth.confirm(question);
      await done;
      expect(auth.service.calls, ['resetLocalData', 'reloadSession']);
      expect(auth.state, isA<AuthConnect>());
    });
  });
}
