// What the gate answers from the first moment of a check until its end.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/services/server_binding_gate.dart';

import '../helpers/fake_audio_focus.dart' show FakeTimers;
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';

const _url = 'http://a';
final _request = Uri.parse('$_url/tracks');

typedef _Held = ({
  ControlledGate server,
  ServerBindingGate gate,
  FakeTimers timers,
});

/// A gate bound to [testInstanceId] at [_url]. The test answers its probes and
/// fires its timers.
Future<_Held> _heldGate() async {
  final db = testDatabase();
  await seedTestBinding(db, baseUrl: _url);
  final timers = FakeTimers();
  final server = ControlledGate(db, timer: timers.create);
  addTearDown(server.dispose);
  return (server: server, gate: server.gate, timers: timers);
}

Future<_Held> _verifiedGate() async {
  final held = await _heldGate();
  await verifyGate(held.server, url: _url, instanceId: testInstanceId);
  return held;
}

void _newConnectionTests() {
  test('a new connection is being checked at once: no answer still says '
      'verified', () async {
    final (:server, :gate, timers: _) = await _verifiedGate();
    final states = <Type>[];
    final sub = gate.states.listen((s) => states.add(s.runtimeType));
    addTearDown(sub.cancel);

    unawaited(gate.startConnection(_url));
    expect(gate.state, isA<BindingVerifying>());
    expect(gate.isVerifiedNow, isFalse);
    expect(gate.verifiedConnection, isNull);
    expect(gate.allowsTokenTo(_request), isFalse);
    var released = false;
    unawaited(gate.awaitVerified().then((_) => released = true));
    await pumpEventQueue();
    expect(released, isFalse);

    server.respond(testInstanceId);
    await pumpEventQueue();
    expect(released, isTrue);
    expect(states, [BindingVerifying, BindingVerified]);
  });

  test('every answer follows the state, at once and after each step', () async {
    final (:server, :gate, :timers) = await _heldGate();
    void connect() => unawaited(gate.startConnection(_url));
    void bound() => server.respond(testInstanceId);
    const checking = BindingVerifying;
    const verified = BindingVerified;
    final steps = <(String, void Function(), Type atOnce, Type then)>[
      ('first connection', connect, checking, checking),
      ('the bound server answers', bound, checking, verified),
      ('the app resumes', connect, checking, checking),
      (
        'the server is unreachable',
        () => server.fail(StateError('down')),
        checking,
        BindingUnverified,
      ),
      ('the retry', timers.fireAll, checking, checking),
      ('the bound server answers it', bound, checking, verified),
      (
        'a 401 that names no server',
        () => gate.checkAfterUnauthorized(_url),
        checking,
        checking,
      ),
      (
        'another server answers',
        () => server.respond('inst-2'),
        checking,
        BindingDifferentServer,
      ),
      ('a connection after it', connect, checking, checking),
      ('the bound server is back', bound, checking, verified),
      ('the connection is stopped', gate.stop, BindingIdle, BindingIdle),
      ('a connection after the stop', connect, checking, checking),
      ('the bound server answers again', bound, checking, verified),
      ('signed out', gate.closeSignedOut, BindingSignedOut, BindingSignedOut),
      (
        'a connection after the sign-out',
        connect,
        BindingSignedOut,
        BindingSignedOut,
      ),
    ];
    void expectState(Type state, String when) {
      expect(gate.state.runtimeType, state, reason: when);
      final isVerified = state == BindingVerified;
      expect(gate.isVerifiedNow, isVerified, reason: when);
      expect(gate.verifiedConnection != null, isVerified, reason: when);
      expect(gate.allowsTokenTo(_request), isVerified, reason: when);
    }

    for (final (step, act, atOnce, then) in steps) {
      act();
      expectState(atOnce, '$step, at once');
      await pumpEventQueue();
      expectState(then, step);
    }
  });
}

/// After a 401 that does not say which server sent it.
void _refusedByAnUnnamedServer() {
  test('a 401 without a server\'s name: no token is sent and streams stay '
      'unavailable until the next good check', () async {
    final (:server, :gate, :timers) = await _verifiedGate();
    void expectWithheld(String when) {
      expect(gate.state, isA<BindingVerifying>(), reason: when);
      expect(gate.allowsTokenTo(_request), isFalse, reason: when);
      expect(_streamsUnavailable(gate), isTrue, reason: when);
    }

    expect(_streamsUnavailable(gate), isFalse);
    final states = <Type>[];
    final sub = gate.states.listen((s) => states.add(s.runtimeType));
    addTearDown(sub.cancel);

    gate.checkAfterUnauthorized(_url);
    expectWithheld('at once');
    await pumpEventQueue();
    expectWithheld('while the server is asked who it is');

    server.fail(StateError('unreachable'));
    await pumpEventQueue();
    expect(gate.state, isA<BindingUnverified>());
    expect(_streamsUnavailable(gate), isTrue);
    timers.fireAll();
    expectWithheld('while it is asked again');

    await pumpEventQueue();
    server.respond(testInstanceId);
    await pumpEventQueue();
    expect(gate.allowsTokenTo(_request), isTrue);
    expect(_streamsUnavailable(gate), isFalse);
    expect(
      states,
      [
        BindingUnverified,
        BindingVerifying,
        BindingUnverified,
        BindingVerifying,
        BindingVerified,
      ],
      reason: 'the first one makes playback take the token from the sources',
    );
  });
}

bool _streamsUnavailable(ServerBindingGate gate) => remoteStreamsUnavailable(
  offline: false,
  gate: gate.state,
  lastVerdictFailed: gate.lastVerdictFailed,
);

void _signOutTests() {
  test(
    'a sign-out may be sent from the first moment of checking a verified '
    'server again, until a check fails or another address is tried',
    () async {
      final (:server, :gate, :timers) = await _heldGate();
      unawaited(gate.startConnection(_url));
      expect(gate.maySendSignOutTo(_url), isFalse, reason: 'never verified');
      await pumpEventQueue();
      server.respond(testInstanceId);
      await pumpEventQueue();

      unawaited(gate.startConnection(_url));
      unawaited(gate.startConnection(_url)); // a second edge during the check
      expect(gate.state, isA<BindingVerifying>());
      expect(gate.maySendSignOutTo(_url), isTrue);
      expect(gate.maySendSignOutTo('http://b'), isFalse);
      expect(gate.allowsTokenTo(_request), isFalse);

      await pumpEventQueue();
      server.fail(StateError('down'));
      await pumpEventQueue();
      expect(gate.maySendSignOutTo(_url), isFalse);
      timers.fireAll();
      expect(gate.state, isA<BindingVerifying>());
      expect(gate.maySendSignOutTo(_url), isFalse, reason: 'the check failed');

      await pumpEventQueue();
      server.respond(testInstanceId);
      await pumpEventQueue();
      expect(gate.maySendSignOutTo(_url), isTrue);
      unawaited(gate.startConnection('http://b'));
      expect(gate.maySendSignOutTo(_url), isFalse);
      expect(gate.maySendSignOutTo('http://b'), isFalse);
      unawaited(gate.startConnection(_url));
      expect(gate.maySendSignOutTo(_url), isFalse);
    },
  );
}

void _waitTests() {
  final ends = <String, (void Function(_Held), bool)>{
    'the bound server answers': ((h) => h.server.respond(testInstanceId), true),
    'another server answers': ((h) => h.server.respond('inst-2'), false),
    'the server is unreachable': (
      (h) => h.server.fail(StateError('down')),
      false,
    ),
    'the connection is stopped': ((h) => h.gate.stop(), false),
    'the longest wait is over': ((h) => h.timers.fireAll(), false),
    'the gate is closed': ((h) => h.gate.dispose(), false),
  };
  for (final MapEntry(key: how, value: (end, allowed)) in ends.entries) {
    test('a wait for the check gives the answer of the strict rule and leaves '
        'no timer: $how', () async {
      final held = await _verifiedGate();
      final gate = held.gate;
      bool? answer;
      bool? elsewhere;
      unawaited(gate.startConnection(_url));
      expect(gate.state, isA<BindingVerifying>());
      unawaited(gate.whenMaySendTokenTo(_url).then((v) => answer = v));
      unawaited(gate.whenMaySendTokenTo('http://b').then((v) => elsewhere = v));
      await pumpEventQueue();
      expect(answer, isNull, reason: 'the check is still running');

      end(held);
      await pumpEventQueue();
      expect(answer, allowed);
      expect(elsewhere, isFalse, reason: 'another address');
      expect(gate.allowsTokenTo(_request), allowed);
      expect(
        held.timers.pending.map((t) => t.$1),
        isNot(contains(ServerBindingGate.tokenWaitBound)),
      );
    });
  }
}

void main() {
  _newConnectionTests();
  _refusedByAnUnnamedServer();
  _signOutTests();
  _waitTests();
}
