// The https rule at connect, sign-in and launch, on a platform that requires
// it: a refused address reaches the transport zero times.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:frontend/services/session/server_address.dart';
import 'package:frontend/services/session_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/devices.dart';
import '../helpers/fake_secure_backend.dart';
import '../helpers/server_binding.dart';
import '../helpers/session_parts.dart';
import '../helpers/test_container.dart';
import '../helpers/test_credentials.dart';
import '../helpers/test_database.dart';

/// The reset's fence cannot be written, so the binding row stays.
class _UnfenceableBinding extends ServerBindingRepository {
  _UnfenceableBinding(super.db);
  @override
  Future<void> fence() async => throw StateError('disk full');
}

late AppDatabase _db;
late ControlledGate _controlled;
late Directory _dir;
late List<http.Request> _requests;

void main() {
  setUp(() async {
    _db = testDatabase();
    _controlled = ControlledGate(_db);
    _dir = await Directory.systemTemp.createTemp('osml-https-');
    _requests = [];
  });

  tearDown(() async {
    _controlled.dispose();
    await _dir.delete(recursive: true);
  });

  _connectTests();
  _signInTests();
  _launchTests();
}

ProviderContainer _scope({
  Credentials? credentials,
  ServerBindingRepository? binding,
  bool serverAnswers = true,
}) {
  final transport = MockClient((req) async {
    _requests.add(req);
    if (!serverAnswers) throw const SocketException('Connection refused');
    return switch (req.url.path) {
      '/app/info' => http.Response(
        jsonEncode({
          'server': {'instance_id': 'inst-1'},
          'auth': {'version': 1},
        }),
        200,
      ),
      '/auth/login' || '/auth/register' => http.Response(
        jsonEncode({
          'token': 't',
          'media_token': 'm',
          'user': {
            'id': 1,
            'username': 'sam',
            'is_admin': false,
            'is_master_admin': false,
          },
          'server_instance_id': 'inst-1',
        }),
        200,
      ),
      _ => http.Response('{"message":"Healthy"}', 200),
    };
  });
  return testContainer(
    db: _db,
    gate: _controlled.gate,
    credentials: credentials,
    overrides: [
      ...sessionApiOverrides(
        authenticated: testApiClient('http://s', transport),
        unauthenticated: (url) => testApiClient(url, transport),
      ),
      ...sessionOverrides(
        store: CredentialStore(
          secure: FakeSecureBackend(),
          directory: _dir,
          capabilities: iPhoneDevice,
        ),
      ),
      capabilitiesProvider.overrideWithValue(iPhoneDevice),
      if (binding != null)
        serverBindingRepositoryProvider.overrideWithValue(binding),
    ],
  );
}

Future<String?> _savedUrl() async => (await SharedPreferences.getInstance())
    .getString(SessionService.serverUrlKey);

void _connectTests() {
  group('connect', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('a refused address sends nothing and is not saved', () async {
      final outcome = await _scope()
          .read(sessionServiceProvider)
          .connect('http://music.example.com');
      expect((outcome as ConnectFailed).message, httpsRequiredMessage);
      expect(_requests, isEmpty);
      expect(await _savedUrl(), isNull);
    });

    test('without a scheme and an answer, http is not asked', () async {
      final outcome = await _scope(
        serverAnswers: false,
      ).read(sessionServiceProvider).connect('music.example.com');
      expect((outcome as ConnectFailed).message, 'Could not reach the server.');
      expect(_requests.map((r) => r.url.origin), ['https://music.example.com']);
    });

    test('saves the cleaned address', () async {
      final outcome = await _scope()
          .read(sessionServiceProvider)
          .connect(' music.example.com/ ');
      expect((outcome as ConnectSucceeded).url, 'https://music.example.com');
      expect(await _savedUrl(), 'https://music.example.com');
    });
  });
}

void _signInTests() {
  group('sign-in', () {
    test('a refused saved address sends nothing', () async {
      SharedPreferences.setMockInitialValues({
        'serverUrl': 'http://music.example.com',
      });
      final session = _scope().read(sessionServiceProvider);
      for (final signIn in [session.login, session.register]) {
        final outcome = await signIn('sam', 'pw');
        expect((outcome as SignInFailed).message, httpsRequiredMessage);
      }
      expect(_requests, isEmpty);
    });

    test('sends the trimmed username and saves the cleaned address', () async {
      SharedPreferences.setMockInitialValues({
        'serverUrl': 'https://music.example.com/',
      });
      final session = _scope().read(sessionServiceProvider);
      for (final signIn in [session.login, session.register]) {
        expect(await signIn('  sam  ', 'pw'), isA<SignInSucceeded>());
      }
      expect(_requests.map((r) => '${r.url}'), [
        'https://music.example.com/auth/login',
        'https://music.example.com/auth/register',
      ]);
      expect(_requests.map((r) => (jsonDecode(r.body) as Map)['username']), [
        'sam',
        'sam',
      ]);
      expect(await _savedUrl(), 'https://music.example.com');
    });
  });
}

void _launchTests() {
  group('launch with a saved http address', () {
    const saved = 'http://music.example.com';

    setUp(() async {
      SharedPreferences.setMockInitialValues({'serverUrl': saved});
      await ServerBindingRepository(
        _db,
      ).ensureBinding(saved, userId: 1, instanceId: 'inst-1');
    });

    test('gives the address state with the text and the sentence', () async {
      final start = await _scope(
        credentials: testCredentials,
      ).read(sessionServiceProvider).resumeSavedSession();
      expect(start.kind, SessionStartKind.serverAddress);
      expect(start.serverUrl, saved);
      expect(start.error, httpsRequiredMessage);
      expect(await _savedUrl(), saved);
    });

    test('sends nothing, also when the app is resumed', () async {
      final c = _scope(credentials: testCredentials);
      await c.read(sessionServiceProvider).resumeSavedSession();
      // A closed gate never completes the run's networked members.
      unawaited(
        c.read(recoveryServiceProvider).runFor(RecoveryTrigger.appResume),
      );
      await pumpEventQueue();
      expect(_requests, isEmpty);
      expect(_controlled.pendingProbes, 0);
    });

    test('sends nothing when a pending reset cannot be finished', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(LocalResetService.resetPendingKey, true);
      final c = _scope(
        credentials: testCredentials,
        binding: _UnfenceableBinding(_db),
      );
      final start = await c.read(sessionServiceProvider).resumeSavedSession();
      expect(start.kind, SessionStartKind.serverAddress);
      expect(start.error, isNot(httpsRequiredMessage));
      unawaited(
        c.read(recoveryServiceProvider).runFor(RecoveryTrigger.appResume),
      );
      await pumpEventQueue();
      expect(_requests, isEmpty);
      expect(_controlled.pendingProbes, 0);
    });
  });
}
