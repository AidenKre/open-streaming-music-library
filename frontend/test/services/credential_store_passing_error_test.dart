// A sign-in reaches the plain file only where secure storage cannot be used
// at all. After any other secure-storage error the save fails and nothing
// changes.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/services/credential_store.dart';
import 'package:frontend/services/session_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_secure_backend.dart';
import '../helpers/server_binding.dart';
import '../helpers/session_parts.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

const _alice = Credentials(
  token: 'api-token-A',
  mediaToken: 'media-token-A',
  userId: 7,
  username: 'alice',
);
const _bob = Credentials(
  token: 'api-token-B',
  mediaToken: 'media-token-B',
  userId: 8,
  username: 'bob',
);

PlatformException _darwin(int status) => PlatformException(
  code: 'Unexpected security result code',
  message: 'Code: $status',
  details: status,
);

final _passing = <String, Object>{
  'a locked device (-25308)': _darwin(-25308),
  'a locked keyring': PlatformException(code: 'KeyringLocked'),
  'a keyring timeout': PlatformException(
    code: 'Libsecret error',
    message: 'Timeout was reached',
  ),
  'an unknown error': StateError('something else'),
};

final _permanent = <String, Object>{
  'no entitlement (-34018)': _darwin(-34018),
  'no keychain (-25291)': _darwin(-25291),
  'no Secret Service': PlatformException(
    code: 'Libsecret error',
    message:
        'The name org.freedesktop.secrets was not provided by any .service '
        'files',
  ),
  'no plugin': MissingPluginException(),
};

late Directory _dir;
late FakeSecureBackend _secure;

CredentialStore _newStore({Directory? directory}) => CredentialStore(
  secure: _secure,
  directory: directory ?? _dir,
  runProcess: (_, _) async => ProcessResult(0, 0, '', ''),
);

File _fallback() => File('${_dir.path}/${CredentialStore.fallbackFileName}');

void main() {
  setUp(() async {
    _dir = await Directory.systemTemp.createTemp('osml-passing-error-');
    _secure = FakeSecureBackend();
  });

  tearDown(() async {
    await _dir.delete(recursive: true);
  });

  group('a passing error', _passingErrorTests);
  group('a passing error changes nothing', _nothingChangesTests);
  group('where secure storage cannot be used at all', _permanentErrorTests);
  group('signing in', _signInTests);
}

void _passingErrorTests() {
  for (final MapEntry(key: name, value: error) in _passing.entries) {
    test('$name fails the save and writes no file', () async {
      final store = _newStore();
      _secure.writeError = error;
      await expectLater(store.save(_alice), throwsA(same(error)));
      expect(_dir.listSync(), isEmpty);
      expect(store.status.value.kind, CredentialStorageKind.unknown);
    });
  }
}

void _nothingChangesTests() {
  test('the older secure value and the status stay', () async {
    final store = _newStore();
    await store.save(_alice);
    final status = store.status.value;
    _secure.writeError = _darwin(-25308);
    await expectLater(store.save(_bob), throwsA(isA<PlatformException>()));
    expect(
      _secure.values[CredentialStore.secureKey],
      jsonEncode(_alice.toJson()),
    );
    expect(_secure.calls.where((c) => c.startsWith('delete')), isEmpty);
    expect(store.status.value, same(status));
  });

  test('an existing file and the reason it is in use stay', () async {
    final store = _newStore();
    _secure.writeError = MissingPluginException('no plugin here');
    await store.save(_alice);
    final content = _fallback().readAsStringSync();
    final reason = store.status.value.reason;
    final status = store.status.value;
    _secure.writeError = _darwin(-25308);
    await expectLater(store.save(_bob), throwsA(isA<PlatformException>()));
    expect(store.status.value, same(status));
    expect(_fallback().readAsStringSync(), content);
    expect(_dir.listSync(), hasLength(1));
    expect(await store.read(), _alice);
    expect(store.status.value.reason, reason);
  });

  test('a run that signed out without clearing anything stays so', () async {
    final blocker = File('${_dir.path}/not-a-directory')
      ..writeAsStringSync('x');
    final store = _newStore(directory: Directory(blocker.path));
    _secure.values[CredentialStore.secureKey] = jsonEncode(_alice.toJson());
    _secure.deleteError = _darwin(-25308);
    await expectLater(store.delete(), throwsA(anything));
    _secure.writeError = _darwin(-25308);
    await expectLater(store.save(_bob), throwsA(isA<PlatformException>()));
    expect(await store.read(), isNull);
    expect(store.clearFailed, isTrue);
  });
}

void _permanentErrorTests() {
  for (final MapEntry(key: name, value: error) in _permanent.entries) {
    test('$name saves to the file', () async {
      final store = _newStore();
      _secure.writeError = error;
      await store.save(_alice);
      expect(Credentials.tryParse(_fallback().readAsStringSync()), _alice);
      expect(store.status.value.kind, CredentialStorageKind.fallbackFile);
    });
  }
}

void _signInTests() {
  final requests = <String>[];
  var rebuilds = 0;

  final transport = MockClient((req) async {
    requests.add('${req.method} ${req.url.path}');
    if (req.url.path == '/auth/logout') return http.Response('', 204);
    return http.Response(
      jsonEncode({
        'token': 'tok',
        'media_token': 'med',
        'server_instance_id': 'inst-1',
        'user': {
          'id': 7,
          'username': 'alice',
          'is_admin': false,
          'is_master_admin': false,
        },
      }),
      req.url.path == '/auth/register' ? 201 : 200,
    );
  });

  SessionService service() {
    requests.clear();
    rebuilds = 0;
    SharedPreferences.setMockInitialValues({'serverUrl': 'http://s'});
    final db = testDatabase();
    final controlled = ControlledGate(db);
    addTearDown(controlled.dispose);
    return testContainer(
      db: db,
      gate: controlled.gate,
      overrides: [
        ...sessionApiOverrides(
          authenticated: testApiClient('http://s', transport),
          unauthenticated: (url) => testApiClient(url, transport),
        ),
        ...sessionOverrides(
          store: _newStore(),
          quiescables: const [],
          resettables: const [],
          onSessionChanged: () async => rebuilds++,
        ),
      ],
    ).read(sessionServiceProvider);
  }

  final attempts = <String, Future<SignInOutcome> Function(SessionService)>{
    'log in': (s) => s.login('alice', 'pw-alice-123'),
    'create account': (s) => s.register('alice', 'pw-alice-123'),
  };
  for (final MapEntry(key: name, value: attempt) in attempts.entries) {
    test('$name fails with the sentence after a passing error', () async {
      final session = service();
      _secure.writeError = _darwin(-25308);
      final outcome = await attempt(session);
      expect(
        outcome,
        isA<SignInFailed>().having(
          (f) => f.message,
          'message',
          'Your sign-in could not be saved on this device.',
        ),
      );
      expect(_dir.listSync(), isEmpty);
      expect(requests.last, 'POST /auth/logout');
      expect(rebuilds, 0);
    });
  }
}
