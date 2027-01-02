// Whether the chosen server takes new accounts, and what Create account does
// where it does not.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/models/app/server_answer.dart';
import 'package:frontend/services/session_service.dart';
import 'package:http/http.dart' as http;

import '../../helpers/fake_clock.dart';
import '../../helpers/held_timers.dart';
import '../../helpers/osml_answers.dart';
import 'auth_harness.dart';

const _closed =
    'This server is not accepting new accounts. Ask the person who runs it.';

ServerAnswered _says(bool? signupEnabled) => ServerAnswered(
  const Duration(milliseconds: 40),
  signupEnabled: signupEnabled,
);

void main() {
  setUp(storedPreferences);
  _createAccountTests();
  _realSessionTests();
}

AuthSignIn _page(AuthHarness auth) => auth.state as AuthSignIn;

void _createAccountTests() {
  group('Create account', () {
    test('asks the saved server when it is opened, which the launch does '
        'not', () async {
      final auth = await AuthHarness.signedOut();
      expect(auth.service.asked, isEmpty);
      auth.commands.pressCreateAccount();
      expect(auth.service.asked, ['https://s']);
      await auth.answer('https://s', _says(true));
      auth.commands.pressHaveAccount();
      auth.commands.pressCreateAccount();
      expect(auth.service.asked, ['https://s']);
      expect(_page(auth).server, _says(true));
    });

    test('keeps its form and sends while the server does not say', () async {
      final auth = await AuthHarness.signedOut();
      auth.commands.pressCreateAccount();
      await auth.answer('https://s', _says(null));
      expect(_page(auth).server, _says(null));
      expect(_page(auth).closedNotice, isNull);
      await auth.commands.register('sam', '12345678', '12345678');
      expect(auth.service.calls, ['register sam']);
    });

    test('has a sentence in place of its form where the server takes no new '
        'accounts, and sends nothing', () async {
      final auth = await AuthHarness.signedOut();
      auth.commands.pressCreateAccount();
      await auth.answer('https://s', _says(false));
      expect(_page(auth).closedNotice, _closed);
      await auth.commands.register('sam', '', '');
      expect(
        auth.state,
        AuthSignIn(
          serverUrl: 'https://s',
          username: 'sam',
          error: _closed,
          isCreatingAccount: true,
          server: _says(false),
        ),
      );
      expect(auth.service.calls, isEmpty);
    });

    test(
      'keeps an answer that arrives while the registration is out',
      () async {
        final auth = await AuthHarness.signedOut();
        auth.commands.pressCreateAccount();
        auth.service.signInGate = Completer<void>();
        final sending = auth.commands.register('sam', '12345678', '12345678');
        await auth.answer('https://s', _says(true));
        expect(_page(auth).isSending, isTrue);
        expect(_page(auth).server, _says(true));
        auth.service.signInGate!.complete();
        await sending;
        expect(_page(auth).server, _says(true));
      },
    );

    test('keeps what the server said when a registration is refused', () async {
      final auth = await AuthHarness.signedOut();
      auth.commands.pressCreateAccount();
      await auth.answer('https://s', _says(true));
      auth.service.outcome = const SignInFailed('Name taken.');
      await auth.commands.register('sam', '12345678', '12345678');
      expect(_page(auth).error, 'Name taken.');
      expect(_page(auth).server, _says(true));
    });

    test('an answer after Change server changes nothing', () async {
      final auth = await AuthHarness.signedOut();
      auth.commands.pressCreateAccount();
      auth.commands.changeServer();
      expect(auth.service.asked, ['https://s']);
      await auth.answer('https://s', _says(false));
      expect(auth.state, AuthConnect(knownServers: const []));
    });
  });
}

http.Response _refusal(int status, String code, String message) =>
    http.Response(
      jsonEncode({
        'detail': {'error': code, 'message': message, 'retryable': false},
      }),
      status,
    );

void _realSessionTests() {
  group('the real session', () {
    final timers = HeldTimers(
      FakeClock(),
      shortest: const Duration(milliseconds: 800),
    );
    test(
      'asks an accepted typed address and no refused one',
      timers.during(() async {
        final (container, requests) = await realSession(
          (_) => http.Response(
            jsonEncode(
              appInfoBody(
                instanceId: 'inst-1',
                auth: {'version': 1, 'signup_enabled': false},
              ),
            ),
            200,
          ),
        );
        final commands = container.read(authCommandsProvider);
        commands.typeAddress('http://music.example.com');
        await timers.elapse(const Duration(milliseconds: 800));
        expect(requests, isEmpty);
        commands.typeAddress('music.example.com');
        await timers.elapse(const Duration(milliseconds: 800));
        final state = await stateWhere(
          container,
          (state) => state is AuthConnect && state.server != null,
        );
        expect((state as AuthConnect).server!.signupEnabled, isFalse);
        expect(
          [for (final request in requests) '${request.url}'],
          ['https://music.example.com/app/info'],
        );
      }),
    );

    test("says the same when the server's own answer refuses a "
        'registration', () async {
      storedPreferences({'serverUrl': 'https://s'});
      var answer = http.Response('{}', 500);
      final (container, _) = await realSession((_) => answer);
      final commands = container.read(authCommandsProvider);
      for (final (refusal, sentence) in [
        (_refusal(403, 'signup_disabled', 'Signup is disabled.'), _closed),
        (_refusal(403, 'user_limit_reached', 'Limit reached.'), _closed),
        (_refusal(409, 'username_taken', 'Name taken.'), 'Name taken.'),
        (_refusal(403, 'forbidden', 'Not allowed here.'), 'Not allowed here.'),
      ]) {
        answer = refusal;
        await commands.register('sam', '12345678', '12345678');
        expect(
          container.read(authStateProvider),
          isSignIn(error: sentence, username: 'sam'),
        );
      }
    });
  });
}
