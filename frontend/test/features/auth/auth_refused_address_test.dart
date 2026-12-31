// The https rule seen from the view model, over the real session on a platform
// that requires it: a refused address reaches the transport zero times.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/devices.dart';
import '../../helpers/fake_secure_backend.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/session_parts.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';
import 'auth_harness.dart';

const _sentence =
    'Use an https:// address. http:// works only for a server on this '
    'computer.';
const _refused = 'http://music.example.com';

Future<(ProviderContainer, List<http.Request>)> _scope() async {
  final db = testDatabase();
  final gate = ControlledGate(db);
  addTearDown(gate.dispose);
  final directory = await Directory.systemTemp.createTemp('osml-auth-');
  addTearDown(() => directory.delete(recursive: true));
  final requests = <http.Request>[];
  final transport = MockClient((request) async {
    requests.add(request);
    return http.Response('{}', 500);
  });
  final container = testContainer(
    db: db,
    gate: gate.gate,
    overrides: [
      ...sessionApiOverrides(
        authenticated: testApiClient('https://s', transport),
        unauthenticated: (url) => testApiClient(url, transport),
      ),
      ...sessionOverrides(
        store: CredentialStore(
          secure: FakeSecureBackend(),
          directory: directory,
          capabilities: iPhoneDevice,
        ),
      ),
      capabilitiesProvider.overrideWithValue(iPhoneDevice),
    ],
  );
  await launched(container);
  return (container, requests);
}

void main() {
  test('a typed address that is refused keeps its text', () async {
    storedPreferences();
    final (container, requests) = await _scope();
    await container.read(authCommandsProvider).connect(_refused);
    expect(
      container.read(authStateProvider),
      AuthConnect(knownServers: const [], address: _refused, error: _sentence),
    );
    expect(requests, isEmpty);
  });

  test('a saved address that is refused at launch gives the same', () async {
    storedPreferences({'serverUrl': _refused});
    final (container, requests) = await _scope();
    expect(
      container.read(authStateProvider),
      AuthConnect(knownServers: const [], address: _refused, error: _sentence),
    );
    expect(requests, isEmpty);
  });

  test('a saved address that is refused at sign-in sends nothing', () async {
    storedPreferences({'serverUrl': 'https://music.example.com'});
    final (container, requests) = await _scope();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString('serverUrl', _refused);
    await container.read(authCommandsProvider).signIn('sam', 'secret-pw');
    expect(
      container.read(authStateProvider),
      isSignIn(error: _sentence, username: 'sam'),
    );
    expect(requests, isEmpty);
  });
}
