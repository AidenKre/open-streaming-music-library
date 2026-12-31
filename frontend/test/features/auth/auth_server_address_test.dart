// What the connect page says about the server at the address in its field.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/models/app/server_answer.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/held_timers.dart';
import 'auth_harness.dart';

const _facts = ServerAnswered(Duration(milliseconds: 40), signupEnabled: true);
const _otherFacts = ServerAnswered(
  Duration(milliseconds: 900),
  signupEnabled: false,
);
const _beforeThePauseEnds = Duration(milliseconds: 799);
const _pause = Duration(milliseconds: 800);

void main() {
  setUp(storedPreferences);
  _askingTests();
  _answerTests();
  _leavingTests();
  _connectTests();
}

/// A test whose pauses are passed by [HeldTimers.elapse].
void _timedTest(String name, Future<void> Function(HeldTimers timers) body) {
  final timers = HeldTimers(
    FakeClock(),
    shortest: const Duration(milliseconds: 100),
  );
  test(name, timers.during(() => body(timers)));
}

/// Types [address], waits for the pause and gives its server's [answer].
Future<void> _typeAndAnswer(
  AuthHarness auth,
  HeldTimers timers,
  String address,
  ServerAnswer? answer,
) async {
  auth.commands.typeAddress(address);
  await timers.elapse(_pause);
  await auth.answer(address, answer);
}

AuthConnect _connectPage({
  ServerAnswered? server,
  String? address,
  String? error,
}) => AuthConnect(
  knownServers: const [],
  address: address,
  error: error,
  server: server,
);

void _askingTests() {
  group('the address in the field', () {
    _timedTest('ten letters typed fast ask once, for the last text, when the '
        'pause after the last one ends', (timers) async {
      final auth = await AuthHarness.launch();
      const address = 'my.nas.lan';
      for (var length = 1; length <= address.length; length++) {
        auth.commands.typeAddress(address.substring(0, length));
        await timers.elapse(_beforeThePauseEnds);
      }
      expect(auth.service.asked, isEmpty);
      await timers.elapse(const Duration(milliseconds: 1));
      expect(auth.service.asked, [address]);
    });

    _timedTest('the beginning of an address asks nothing', (timers) async {
      final auth = await AuthHarness.launch();
      const beginnings = [
        'mus',
        'music.',
        '192.168.',
        '192.168.1',
        'https:',
        'https:/',
        'https://',
        'http://nas',
      ];
      for (final typed in beginnings) {
        auth.commands.typeAddress(typed);
        await timers.elapse(_pause);
      }
      auth.commands.typeAddress('my.nas.lan');
      auth.commands.typeAddress('mus');
      await timers.elapse(_pause);
      expect(auth.service.asked, isEmpty);
      const whole = [
        'localhost',
        'nas:8000',
        'http://[fe80::1]',
        '192.168.1.20',
        'a.example',
      ];
      for (final typed in whole) {
        auth.commands.typeAddress(typed);
        await timers.elapse(_pause);
      }
      expect(auth.service.asked, whole);
    });

    _timedTest('the same text again, also with a space, asks nothing and '
        'keeps the facts', (timers) async {
      final auth = await AuthHarness.launch();
      await _typeAndAnswer(auth, timers, 'a.example', _facts);
      auth.commands.typeAddress('a.example ');
      expect(auth.state, _connectPage(server: _facts));
      await timers.elapse(_pause);
      expect(auth.service.asked, ['a.example']);
    });
  });
}

void _answerTests() {
  group('an answer', () {
    _timedTest('is in the state until the address changes', (timers) async {
      final auth = await AuthHarness.launch();
      await _typeAndAnswer(auth, timers, 'a.example', _facts);
      expect(auth.state, _connectPage(server: _facts));
      auth.commands.typeAddress('a.exampl');
      expect(auth.state, _connectPage());
    });

    _timedTest('for an older address changes nothing, before or after the '
        'newer one', (timers) async {
      final auth = await AuthHarness.launch();
      for (final address in ['one.example', 'two.example', 'six.example']) {
        auth.commands.typeAddress(address);
        await timers.elapse(_pause);
      }
      await auth.answer('one.example', _facts);
      expect(auth.state, _connectPage());
      await auth.answer('six.example', _otherFacts);
      await auth.answer('two.example', _facts);
      expect(auth.state, _connectPage(server: _otherFacts));
    });

    _timedTest('that is silent or refused gives no facts and no error', (
      timers,
    ) async {
      final auth = await AuthHarness.launch();
      await _typeAndAnswer(auth, timers, 'a.example', const ServerSilent());
      expect(auth.state, _connectPage());
      await _typeAndAnswer(auth, timers, 'b.example', null);
      expect(auth.state, _connectPage());
    });
  });
}

void _leavingTests() {
  group('leaving the page', () {
    _timedTest('before the pause ends asks nothing', (timers) async {
      final auth = await AuthHarness.launch();
      auth.commands.typeAddress('a.example');
      await timers.elapse(_beforeThePauseEnds);
      await auth.commands.connect('a.example');
      expect(auth.state, isA<AuthSignIn>());
      await timers.elapse(_pause);
      final closed = await AuthHarness.launch();
      closed.commands.typeAddress('a.example');
      closed.container.dispose();
      await timers.elapse(_pause);
      expect([...auth.service.asked, ...closed.service.asked], isEmpty);
    });

    _timedTest('while a question is out drops its answer, and the next page '
        'asks for the same text again', (timers) async {
      final auth = await AuthHarness.launch();
      auth.commands.typeAddress('a.example');
      await timers.elapse(_pause);
      await auth.commands.connect('a.example');
      await auth.answer('a.example', _facts);
      expect(auth.state, const AuthSignIn(serverUrl: 'a.example'));
      auth.commands.changeServer();
      auth.commands.typeAddress('a.example');
      await timers.elapse(_pause);
      expect(auth.service.asked, ['a.example', 'a.example']);
    });
  });
}

void _connectTests() {
  group('Connect', () {
    _timedTest('keeps the facts through a failure, and takes them to signing '
        'in', (timers) async {
      final auth = await AuthHarness.launch();
      auth.commands.typeAddress('a.example');
      await timers.elapse(_pause);
      auth.service.connectGate = Completer<void>();
      auth.service.connectError = 'Could not reach the server.';
      final connecting = auth.commands.connect('a.example');
      await auth.answer('a.example', _facts);
      expect((auth.state as AuthConnect).server, _facts);
      expect((auth.state as AuthConnect).isConnecting, isTrue);
      auth.service.connectGate!.complete();
      await connecting;
      expect(
        auth.state,
        _connectPage(
          address: 'a.example',
          error: 'Could not reach the server.',
          server: _facts,
        ),
      );
      auth.service.connectError = null;
      await auth.commands.connect('a.example');
      expect(
        auth.state,
        const AuthSignIn(serverUrl: 'a.example', server: _facts),
      );
    });

    _timedTest('takes no facts to signing in when the field was changed while '
        'it was out', (timers) async {
      final auth = await AuthHarness.launch();
      auth.service.connectGate = Completer<void>();
      final connecting = auth.commands.connect('a.example');
      await _typeAndAnswer(auth, timers, 'b.example', _otherFacts);
      auth.service.connectGate!.complete();
      await connecting;
      expect(auth.state, const AuthSignIn(serverUrl: 'a.example'));
    });

    _timedTest('to another address than the typed one drops its facts', (
      timers,
    ) async {
      final auth = await AuthHarness.launch();
      await _typeAndAnswer(auth, timers, 'a.example', _facts);
      auth.service.connectGate = Completer<void>();
      final connecting = auth.commands.connect('https://known.example');
      expect((auth.state as AuthConnect).server, isNull);
      auth.service.connectGate!.complete();
      await connecting;
      expect(auth.state, const AuthSignIn(serverUrl: 'https://known.example'));
    });
  });
}
