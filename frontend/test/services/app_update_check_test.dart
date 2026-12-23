// The server's minimum app number: the comparison, and the value read at
// connect and at launch without blocking either.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app_number.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/session/app_update_check.dart';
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

late AppDatabase _db;
late Directory _dir;
late int? _minimum;

void main() {
  setUp(() async {
    _db = testDatabase();
    _dir = await Directory.systemTemp.createTemp('osml-app-number-');
    _minimum = appNumber + 1;
  });

  tearDown(() => _dir.delete(recursive: true));

  _comparisonTests();
  _connectTests();
  _launchTests();
}

/// A scope with the product's own binding gate over a server that states
/// [_minimum].
ProviderContainer _scope({Credentials? credentials}) {
  final transport = MockClient((req) async {
    return switch (req.url.path) {
      '/app/info' => http.Response(
        jsonEncode({
          'server': {'instance_id': 'inst-1', 'min_app_number': _minimum},
          'auth': {'version': 1},
        }),
        200,
      ),
      '/auth/login' => http.Response(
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
    credentials: credentials,
    sessionUrl: 'http://s',
    overrides: [
      httpClientProvider.overrideWithValue(transport),
      unauthenticatedApiClientProvider.overrideWithValue(
        (url) => testApiClient(url, transport),
      ),
      ...sessionOverrides(
        store: CredentialStore(secure: FakeSecureBackend(), directory: _dir),
      ),
    ],
  );
}

void _comparisonTests() {
  test('only a number above the app number needs a newer app', () {
    expect(needsNewerApp(appNumber + 1), isTrue);
    expect(needsNewerApp(appNumber), isFalse);
    expect(needsNewerApp(0), isFalse);
    expect(needsNewerApp(null), isFalse);
  });

  test('the value is false until a server has been read', () {
    expect(_scope().read(serverNeedsNewerAppProvider), isFalse);
  });
}

void _connectTests() {
  group('connect', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('a higher number sets the value; connect and sign-in go on', () async {
      final c = _scope();
      final session = c.read(sessionServiceProvider);
      expect(await session.connect('http://s'), isA<ConnectSucceeded>());
      expect(c.read(serverNeedsNewerAppProvider), isTrue);
      expect(await session.login('sam', 'pw'), isA<SignInSucceeded>());
    });

    test('a later answer without a minimum clears the value', () async {
      final c = _scope();
      final session = c.read(sessionServiceProvider);
      await session.connect('http://s');
      expect(c.read(serverNeedsNewerAppProvider), isTrue);
      _minimum = null;
      await session.connect('http://s');
      expect(c.read(serverNeedsNewerAppProvider), isFalse);
    });
  });
}

void _launchTests() {
  group('launch', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({'serverUrl': 'http://s'});
      await seedTestBinding(_db, baseUrl: 'http://s');
    });

    test('a higher number sets the value; the launch goes on', () async {
      final c = _scope(credentials: testCredentials);
      final start = await c.read(sessionServiceProvider).resumeSavedSession();
      expect(start.kind, SessionStartKind.online);
      await c.read(serverBindingGateProvider).awaitVerified();
      expect(c.read(serverNeedsNewerAppProvider), isTrue);
    });
  });
}
