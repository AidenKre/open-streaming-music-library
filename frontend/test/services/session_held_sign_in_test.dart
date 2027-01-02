// A sign-in as another user than the bound one is held until the person has
// answered: cancelled, it goes back to the server; confirmed, it is saved after
// the reset. Each happens once.
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/session_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_secure_backend.dart';
import '../helpers/server_binding.dart';
import '../helpers/session_parts.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

const _loggedOut = '/auth/logout Bearer tok-bob';

late AppDatabase _db;
late TestCredentialStore _store;

/// The requests and the wipes, in order; a wipe with the user stored then.
late List<String> _log;

Future<String?> _storedUser() async => (await _store.read())?.username;

Future<String?> _savedAddress() async => (await SharedPreferences.getInstance())
    .getString(SessionService.serverUrlKey);

/// A server where bob signs in, on a device bound to user 7 there.
Future<SessionService> _holdingBob() async {
  await ServerBindingRepository(
    _db,
  ).ensureBinding('https://a', userId: 7, instanceId: 'inst-1');
  final transport = MockClient((request) async {
    final bearer = request.headers['Authorization'];
    _log.add([request.url.path, ?bearer].join(' '));
    return http.Response(
      jsonEncode({
        'token': 'tok-bob',
        'media_token': 'med-bob',
        'server_instance_id': 'inst-1',
        'user': {
          'id': 8,
          'username': 'bob',
          'is_admin': false,
          'is_master_admin': false,
        },
      }),
      200,
    );
  });
  final service = _scope(transport).read(sessionServiceProvider);
  expect(
    await service.login('bob', 'pw-bob-123'),
    isA<SignInNeedsUserSwitch>(),
  );
  _log.clear();
  return service;
}

ProviderContainer _scope(http.Client transport) {
  final gate = ControlledGate(_db);
  addTearDown(gate.dispose);
  return testContainer(
    db: _db,
    gate: gate.gate,
    overrides: [
      ...sessionApiOverrides(
        authenticated: testApiClient('https://a', transport),
        unauthenticated: (url) => testApiClient(url, transport),
      ),
      ...sessionOverrides(
        store: _store,
        quiescables: const [],
        resettables: [
          ClearPrefsWipe(keepMarker: true),
          RecordingWipe(
            'rows',
            _log,
            onReset: () async => _log.add('stored: ${await _storedUser()}'),
          ),
        ],
      ),
    ],
  );
}

void _cancelled() {
  test('cancelling twice gives the sign-in back once, and a later switch to '
      'another server saves only that address', () async {
    final service = await _holdingBob();

    await service.cancelHeldSignIn();
    await service.cancelHeldSignIn();
    expect(_log, [_loggedOut]);

    expect(await service.resetForNewServer('https://b'), isNull);
    expect(_log, [_loggedOut, 'wipe:rows', 'stored: null']);
    expect(await _savedAddress(), 'https://b');
    expect(await _storedUser(), isNull);
    expect(await ServerBindingRepository(_db).current(), isNull);
  });
}

void _confirmed() {
  test('confirming saves the sign-in after the reset; a second confirm and a '
      'late cancel do nothing', () async {
    final service = await _holdingBob();

    expect(await service.confirmHeldSignIn(), isNull);
    expect(_log, ['wipe:rows', 'stored: null']);
    expect(await _storedUser(), 'bob');
    expect(await _savedAddress(), 'https://a');

    expect(await service.confirmHeldSignIn(), isNull);
    await service.cancelHeldSignIn();
    expect(_log, ['wipe:rows', 'stored: null']);
    expect(await _storedUser(), 'bob');
  });
}

void main() {
  setUp(() {
    _db = testDatabase();
    _store = TestCredentialStore(secure: FakeSecureBackend());
    _log = [];
    SharedPreferences.setMockInitialValues({
      SessionService.serverUrlKey: 'https://a',
    });
  });

  _cancelled();
  _confirmed();
}
