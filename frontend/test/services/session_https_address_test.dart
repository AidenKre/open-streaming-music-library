// The https rule at connect, sign-in and launch, on a platform that requires
// it: a refused address reaches the transport zero times.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/providers/https_required_provider.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:frontend/services/session/server_address.dart';
import 'package:frontend/services/session_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_secure_backend.dart';
import '../helpers/server_binding.dart';
import '../helpers/session_parts.dart';
import '../helpers/test_container.dart';
import '../helpers/test_credentials.dart';
import '../helpers/test_database.dart';

void main() {
  late AppDatabase db;
  late ControlledGate controlled;
  late Directory dir;
  late List<http.Request> requests;

  setUp(() async {
    db = testDatabase();
    controlled = ControlledGate(db);
    dir = await Directory.systemTemp.createTemp('osml-https-');
    requests = [];
  });

  tearDown(() async {
    controlled.dispose();
    await dir.delete(recursive: true);
  });

  ProviderContainer scope({Credentials? credentials}) {
    final transport = MockClient((req) async {
      requests.add(req);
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
      db: db,
      gate: controlled.gate,
      credentials: credentials,
      overrides: [
        ...sessionApiOverrides(
          authenticated: testApiClient('http://s', transport),
          unauthenticated: (url) => testApiClient(url, transport),
        ),
        ...sessionOverrides(
          store: CredentialStore(secure: FakeSecureBackend(), directory: dir),
        ),
        httpsRequiredProvider.overrideWithValue(true),
      ],
    );
  }

  Future<String?> savedUrl() async => (await SharedPreferences.getInstance())
      .getString(SessionService.serverUrlKey);

  group('connect', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('a refused address sends nothing and is not saved', () async {
      final outcome = await scope()
          .read(sessionServiceProvider)
          .connect('http://music.example.com');
      expect((outcome as ConnectFailed).message, httpsRequiredMessage);
      expect(requests, isEmpty);
      expect(await savedUrl(), isNull);
    });

    test('saves the cleaned address', () async {
      final outcome = await scope()
          .read(sessionServiceProvider)
          .connect(' music.example.com/ ');
      expect((outcome as ConnectSucceeded).url, 'https://music.example.com');
      expect(await savedUrl(), 'https://music.example.com');
    });
  });

  group('sign-in', () {
    test('a refused saved address sends nothing', () async {
      SharedPreferences.setMockInitialValues({
        'serverUrl': 'http://music.example.com',
      });
      final session = scope().read(sessionServiceProvider);
      for (final signIn in [session.login, session.register]) {
        final outcome = await signIn('sam', 'pw');
        expect((outcome as SignInFailed).message, httpsRequiredMessage);
      }
      expect(requests, isEmpty);
    });

    test('sends the trimmed username and saves the cleaned address', () async {
      SharedPreferences.setMockInitialValues({
        'serverUrl': 'https://music.example.com/',
      });
      final session = scope().read(sessionServiceProvider);
      for (final signIn in [session.login, session.register]) {
        expect(await signIn('  sam  ', 'pw'), isA<SignInSucceeded>());
      }
      expect(requests.map((r) => '${r.url}'), [
        'https://music.example.com/auth/login',
        'https://music.example.com/auth/register',
      ]);
      expect(requests.map((r) => (jsonDecode(r.body) as Map)['username']), [
        'sam',
        'sam',
      ]);
      expect(await savedUrl(), 'https://music.example.com');
    });
  });

  group('launch with a saved http address', () {
    const saved = 'http://music.example.com';

    setUp(() async {
      SharedPreferences.setMockInitialValues({'serverUrl': saved});
      await ServerBindingRepository(
        db,
      ).ensureProvisional(saved, userId: 1, instanceId: 'inst-1');
    });

    test('gives the address state with the text and the sentence', () async {
      final start = await scope(
        credentials: testCredentials,
      ).read(sessionServiceProvider).resumeSavedSession();
      expect(start.kind, SessionStartKind.serverAddress);
      expect(start.serverUrl, saved);
      expect(start.error, httpsRequiredMessage);
      expect(await savedUrl(), saved);
    });

    test('sends nothing, also when the app is resumed', () async {
      final c = scope(credentials: testCredentials);
      await c.read(sessionServiceProvider).resumeSavedSession();
      // A closed gate never completes the run's networked members.
      unawaited(
        c.read(recoveryServiceProvider).runFor(RecoveryTrigger.appResume),
      );
      await pumpEventQueue();
      expect(requests, isEmpty);
      expect(controlled.pendingProbes, 0);
    });
  });
}
