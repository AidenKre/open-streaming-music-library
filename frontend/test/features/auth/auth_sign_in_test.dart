import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/services/session_service.dart';

import 'auth_harness.dart';

void main() {
  setUp(storedPreferences);
  _connectTests();
  _signInTests();
  _pageTests();
  _oneAtATimeTests();
}

void _connectTests() {
  group('connect', () {
    test('a failure keeps the address and shows why; success opens signing '
        'in', () async {
      final auth = await AuthHarness.launch();
      auth.service.connectError = 'Could not reach the server.';
      await auth.commands.connect('https://typo');
      expect(
        auth.state,
        AuthConnect(
          knownServers: const [],
          address: 'https://typo',
          error: 'Could not reach the server.',
        ),
      );
      auth.service.connectError = null;
      await auth.commands.connect('https://ok');
      expect(auth.state, const AuthSignIn(serverUrl: 'https://ok'));
    });

    test('a blank address sends nothing', () async {
      final auth = await AuthHarness.launch();
      await auth.commands.connect('  ');
      expect(auth.state, AuthConnect(knownServers: const []));
      expect(auth.service.connects, 0);
    });

    test('a fault says the address was not saved', () async {
      final auth = await AuthHarness.launch();
      auth.service.connectThrows = StateError('database is locked');
      await auth.commands.connect('https://x');
      expect(
        auth.state,
        AuthConnect(
          knownServers: const [],
          address: 'https://x',
          error: 'This device could not save the server address.',
        ),
      );
    });
  });
}

void _signInTests() {
  group('signing in', () {
    test("a refusal shows the server's sentence and keeps the name", () async {
      final auth = await AuthHarness.signedOut();
      auth.service.outcome = const SignInFailed(
        'Too many attempts. Try again in a few minutes.',
      );
      await auth.commands.signIn('sam', 'secret-pw');
      expect(
        auth.state,
        isSignIn(
          error: 'Too many attempts. Try again in a few minutes.',
          username: 'sam',
        ),
      );
    });

    test('a fault ends the attempt with a sentence, and the next press sends '
        'again', () async {
      final auth = await AuthHarness.signedOut();
      auth.service.signInThrows = StateError('database is locked');
      await auth.commands.signIn('sam', 'secret-pw');
      expect(
        auth.state,
        isSignIn(error: 'Could not finish signing in.', username: 'sam'),
      );
      await auth.commands.signIn('sam', 'secret-pw');
      auth.commands.pressCreateAccount();
      await auth.commands.register('sam', '12345678', '12345678');
      expect(
        auth.state,
        isSignIn(error: 'Could not finish signing in.', username: 'sam'),
      );
      expect(auth.service.calls, ['login sam', 'login sam', 'register sam']);
    });

    test('a refusal on Create account stays there', () async {
      final auth = await AuthHarness.signedOut();
      auth.service.outcome = const SignInFailed('Sign-up is closed.');
      auth.commands.pressCreateAccount();
      await auth.commands.register('sam', '12345678', '12345678');
      expect(
        auth.state,
        const AuthSignIn(
          serverUrl: 'https://s',
          username: 'sam',
          error: 'Sign-up is closed.',
          isCreatingAccount: true,
        ),
      );
    });

    test('input is checked before anything is sent', () async {
      final auth = await AuthHarness.signedOut();
      await auth.commands.signIn(' ', 'secret-pw');
      expect(
        auth.state,
        isSignIn(error: 'Enter your username and password.', username: ' '),
      );
      auth.commands.pressCreateAccount();
      await auth.commands.register('sam', '1234567', '1234567');
      expect(
        (auth.state as AuthSignIn).error,
        'Use at least 8 characters for the password.',
      );
      await auth.commands.register('sam', '12345678', '12345670');
      expect((auth.state as AuthSignIn).error, 'The passwords do not match.');
      expect(auth.service.calls, isEmpty);
      await auth.commands.register('sam', '12345678', '12345678');
      expect(auth.service.calls, ['register sam']);
    });
  });
}

void _pageTests() {
  group('Create account and Have account', () {
    test('change the phase of one state, keep the name and drop the error, '
        'and send no destination', () async {
      final auth = await AuthHarness.signedOut();
      auth.service.outcome = const SignInFailed('Wrong password.');
      await auth.commands.signIn('sam', 'secret-pw');
      auth.commands.pressCreateAccount();
      expect(
        auth.state,
        const AuthSignIn(
          serverUrl: 'https://s',
          username: 'sam',
          isCreatingAccount: true,
        ),
      );
      auth.commands.pressHaveAccount();
      expect(
        auth.state,
        const AuthSignIn(serverUrl: 'https://s', username: 'sam'),
      );
      expect(auth.container.read(effectsQueueProvider), isEmpty);
    });

    test('Change server goes back to connecting', () async {
      final auth = await AuthHarness.signedOut();
      auth.commands.changeServer();
      expect(auth.state, AuthConnect(knownServers: const []));
    });
  });
}

void _oneAtATimeTests() {
  group('while something is out', () {
    test('a second connect sends nothing', () async {
      final auth = await AuthHarness.launch();
      auth.service.connectGate = Completer<void>();
      final first = auth.commands.connect('https://a');
      expect((auth.state as AuthConnect).isConnecting, isTrue);
      await auth.commands.connect('https://b');
      auth.service.connectGate!.complete();
      await first;
      expect(auth.service.connects, 1);
    });

    test('a sign-in refuses every other press', () async {
      final auth = await AuthHarness.signedOut();
      auth.service.signInGate = Completer<void>();
      final first = auth.commands.signIn('sam', 'secret-pw');
      const sending = AuthSignIn(
        serverUrl: 'https://s',
        username: 'sam',
        isSending: true,
      );
      expect(auth.state, sending);
      await auth.commands.signIn('bob', 'secret-pw');
      await auth.commands.register('bob', '12345678', '12345678');
      auth.commands.pressCreateAccount();
      auth.commands.changeServer();
      await auth.commands.disconnect();
      expect(auth.state, sending);
      expect(auth.openQuestion, isNull);
      auth.service.signInGate!.complete();
      await first;
      expect(auth.service.calls, ['login sam']);
      auth.commands.changeServer();
      expect(auth.state, isA<AuthConnect>());
    });
  });
}
