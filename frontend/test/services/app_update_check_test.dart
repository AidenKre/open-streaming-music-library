// The server's breaking change count: the comparison, and the value read at
// connect and at launch without blocking either.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/breaking_change_count.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/session/app_update_check.dart';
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

late AppDatabase _db;
late Directory _dir;
late int? _count;

void main() {
  setUp(() async {
    _db = testDatabase();
    _dir = await Directory.systemTemp.createTemp('osml-update-check-');
    _count = breakingChangeCount + 1;
  });

  tearDown(() => _dir.delete(recursive: true));

  _comparisonTests();
  _connectTests();
  _launchTests();
}

/// A scope with the product's own binding gate over a server that states
/// [_count].
ProviderContainer _scope({Credentials? credentials}) {
  final transport = MockClient((req) async {
    return switch (req.url.path) {
      '/app/info' => http.Response(
        jsonEncode({
          'server': {'instance_id': 'inst-1', 'breaking_change_count': _count},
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
        store: CredentialStore(
          secure: FakeSecureBackend(),
          directory: _dir,
          capabilities: iPhoneDevice,
        ),
      ),
    ],
  );
}

void _comparisonTests() {
  test('the lower side needs the update', () {
    expect(updateNeeded(breakingChangeCount + 1), UpdateNeeded.app);
    expect(updateNeeded(breakingChangeCount), UpdateNeeded.none);
    expect(updateNeeded(breakingChangeCount - 1), UpdateNeeded.server);
    expect(updateNeeded(null), UpdateNeeded.none);
  });

  test('nothing is asked for until a server has been read', () {
    expect(_scope().read(updateNeededProvider), UpdateNeeded.none);
  });
}

void _connectTests() {
  group('connect', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('a higher number sets the value; connect and sign-in go on', () async {
      final c = _scope();
      final session = c.read(sessionServiceProvider);
      expect(await session.connect('http://s'), isA<ConnectSucceeded>());
      expect(c.read(updateNeededProvider), UpdateNeeded.app);
      expect(await session.login('sam', 'pw'), isA<SignInSucceeded>());
    });

    test('a lower number asks for a server update; connect goes on', () async {
      _count = breakingChangeCount - 1;
      final c = _scope();
      final session = c.read(sessionServiceProvider);
      expect(await session.connect('http://s'), isA<ConnectSucceeded>());
      expect(c.read(updateNeededProvider), UpdateNeeded.server);
    });

    test('a later answer without a count clears the value', () async {
      final c = _scope();
      final session = c.read(sessionServiceProvider);
      await session.connect('http://s');
      expect(c.read(updateNeededProvider), UpdateNeeded.app);
      _count = null;
      await session.connect('http://s');
      expect(c.read(updateNeededProvider), UpdateNeeded.none);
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
      expect(c.read(updateNeededProvider), UpdateNeeded.app);
    });
  });
}
