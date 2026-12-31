// The servers this device signed in to: what the list keeps, and that every
// successful sign-in, and no other, writes it.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/known_server.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/local_resettable.dart';
import 'package:frontend/services/recap_export_files.dart';
import 'package:frontend/services/session/known_servers.dart';
import 'package:frontend/services/session_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/fake_clock.dart';
import '../helpers/fake_secure_backend.dart';
import '../helpers/server_binding.dart';
import '../helpers/session_parts.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

class _NoDownloads extends Fake implements DownloadManager {
  @override
  int get resetPriority => ResetPriority.deleteFiles;
  @override
  Future<void> resetLocalState() async {}
}

class _NoCoverFiles extends Fake implements LocalCoverArtStore {
  @override
  int get resetPriority => ResetPriority.deleteFiles;
  @override
  Future<void> resetLocalState() async {}
}

class _NoRecapFiles extends Fake implements RecapExportFiles {
  @override
  int get resetPriority => ResetPriority.deleteFiles;
  @override
  Future<void> resetLocalState() async {}
}

/// The real preferences, except that saving the server list throws.
class _ListUnwritable extends Fake implements SharedPreferences {
  _ListUnwritable(this._real);
  final SharedPreferences _real;
  int refused = 0;
  @override
  Object? get(String key) => _real.get(key);
  @override
  bool? getBool(String key) => _real.getBool(key);
  @override
  String? getString(String key) => _real.getString(key);
  @override
  Set<String> getKeys() => _real.getKeys();
  @override
  Future<bool> remove(String key) => _real.remove(key);
  @override
  Future<bool> setBool(String key, bool value) => _real.setBool(key, value);
  @override
  Future<bool> setString(String key, String value) async {
    if (key == KnownServers.prefsKey) {
      refused++;
      throw StateError('disk full');
    }
    return _real.setString(key, value);
  }
}

late AppDatabase _db;
late ControlledGate _controlled;
late Directory _dir;
late FakeKeychainStore _store;
late FakeClock _clock;
late String _instanceId;
late int _authStatus;

void main() {
  setUp(() async {
    _db = testDatabase();
    _controlled = ControlledGate(_db);
    _dir = await Directory.systemTemp.createTemp('osml-known-');
    _store = FakeKeychainStore(FakeSecureBackend(), _dir);
    _clock = FakeClock(startUtcMs: 5000);
    _instanceId = 'inst-1';
    _authStatus = 200;
    SharedPreferences.setMockInitialValues({'serverUrl': 'https://srv'});
  });

  tearDown(() async {
    _controlled.dispose();
    await _dir.delete(recursive: true);
  });

  _listTests();
  _storedTextTests();
  _signInTests();
  _resetTests();
}

ProviderContainer _scope({SharedPreferences? preferences}) {
  final transport = MockClient((req) async {
    if (!req.url.path.startsWith('/auth/')) return http.Response('{}', 200);
    if (req.url.path == '/auth/logout') return http.Response('', 204);
    return http.Response(
      jsonEncode({
        'token': 'secret-token',
        'media_token': 'secret-media',
        'server_instance_id': _instanceId,
        'user': {
          'id': 7,
          'username': 'alice',
          'is_admin': false,
          'is_master_admin': false,
        },
      }),
      _authStatus,
    );
  });
  return testContainer(
    db: _db,
    gate: _controlled.gate,
    clock: _clock,
    overrides: [
      ...sessionApiOverrides(
        authenticated: testApiClient('https://srv', transport),
        unauthenticated: (url) => testApiClient(url, transport),
      ),
      ...sessionOverrides(store: _store, quiescables: const []),
      downloadManagerProvider.overrideWithValue(_NoDownloads()),
      localCoverArtStoreProvider.overrideWithValue(_NoCoverFiles()),
      recapExportFilesProvider.overrideWithValue(_NoRecapFiles()),
      coverArtCacheProvider.overrideWithValue(CoverArtCacheManager.noop()),
      if (preferences != null)
        sharedPreferencesProvider.overrideWith((_) async => preferences),
    ],
  );
}

Future<SharedPreferences> _prefs() => SharedPreferences.getInstance();

Future<List<String>> _addresses(ProviderContainer c) async => [
  for (final server in await c.read(knownServersProvider).read())
    server.address,
];

Future<SignInOutcome> _signInTo(ProviderContainer c, String saved) async {
  await (await _prefs()).setString(SessionService.serverUrlKey, saved);
  return c.read(sessionServiceProvider).login('alice', 'pw');
}

void _listTests() {
  group('the list', () {
    test('a sixth server drops the oldest', () async {
      final c = _scope();
      for (final name in ['f', 'e', 'd', 'c', 'b', 'a']) {
        await c.read(knownServersProvider).record('https://$name');
        _clock.advance(const Duration(seconds: 1));
      }
      expect(await _addresses(c), [
        'https://a',
        'https://b',
        'https://c',
        'https://d',
        'https://e',
      ]);
    });

    test('signing in again moves a server to the top with the new time and '
        'no second entry', () async {
      final c = _scope();
      final known = c.read(knownServersProvider);
      await known.record('https://a');
      await known.record('https://b');
      _clock.advance(const Duration(seconds: 2));
      await known.record('https://a');
      expect(await known.read(), const [
        KnownServer('https://a', signedInAtUtcMs: 7000),
        KnownServer('https://b', signedInAtUtcMs: 5000),
      ]);
    });

    test(
      'at the same time of the clock the later sign-in stays first',
      () async {
        final c = _scope();
        final known = c.read(knownServersProvider);
        await known.record('https://b');
        await known.record('https://a');
        expect(await _addresses(c), ['https://a', 'https://b']);
      },
    );

    test('two sign-ins written at once are both kept', () async {
      final c = _scope();
      final known = c.read(knownServersProvider);
      await Future.wait([known.record('https://b'), known.record('https://a')]);
      expect(await _addresses(c), ['https://a', 'https://b']);
    });

    test('over many sign-ins the newest is first, no server is twice and at '
        'most five are kept', () async {
      final c = _scope();
      final known = c.read(knownServersProvider);
      for (var step = 0; step < 40; step++) {
        final address = 'https://s${(step * step + step ~/ 3) % 8}';
        await known.record(address);
        final kept = await _addresses(c);
        expect(kept.first, address, reason: 'step $step');
        expect(kept.toSet(), hasLength(kept.length), reason: 'step $step');
        expect(kept.length, lessThanOrEqualTo(5), reason: 'step $step');
      }
      expect(await _addresses(c), hasLength(5));
    });
  });
}

void _storedTextTests() {
  group('the stored text', () {
    test('holds the address and the time only, without a user name', () async {
      final c = _scope();
      await c
          .read(knownServersProvider)
          .record('https://bob:pw@srv:8443/music');
      expect(
        (await _prefs()).getString(KnownServers.prefsKey),
        '[{"address":"https://srv:8443/music","signedInAtUtcMs":5000}]',
      );
    });

    test('that cannot be read gives an empty list, and the next sign-in '
        'writes a new one', () async {
      for (final Object stored in [
        'not json',
        '{}',
        '[1]',
        '[{"address":"https://a"}]',
        '[{"address":1,"signedInAtUtcMs":1}]',
        '[{"address":"https://a","signedInAtUtcMs":1},null]',
        42,
      ]) {
        SharedPreferences.setMockInitialValues({KnownServers.prefsKey: stored});
        final c = _scope();
        expect(await _addresses(c), isEmpty, reason: '$stored');
        await c.read(knownServersProvider).record('https://b');
        expect(await _addresses(c), ['https://b'], reason: '$stored');
      }
    });
  });
}

void _signInTests() {
  group('a sign-in', () {
    test(
      'two spellings of one address are one entry, the cleaned one',
      () async {
        final c = _scope();
        expect(await _signInTo(c, 'HTTPS://SRV:443/'), isA<SignInSucceeded>());
        expect(await _signInTo(c, 'https://srv'), isA<SignInSucceeded>());
        expect(await _addresses(c), ['https://srv']);
      },
    );

    test('that fails writes nothing, at the server or on the device', () async {
      final c = _scope();
      _authStatus = 401;
      expect(await _signInTo(c, 'https://srv'), isA<SignInFailed>());
      expect((await _prefs()).containsKey(KnownServers.prefsKey), isFalse);
      _authStatus = 200;
      await File('${_dir.path}/blocker').writeAsString('x');
      _store = FakeKeychainStore(
        FakeSecureBackend()..writeError = StateError('keychain locked'),
        Directory('${_dir.path}/blocker'),
      );
      final blocked = _scope();
      expect(await _signInTo(blocked, 'https://srv'), isA<SignInFailed>());
      expect((await _prefs()).containsKey(KnownServers.prefsKey), isFalse);
      _store = FakeKeychainStore(FakeSecureBackend(), _dir);
      expect(await _signInTo(_scope(), 'https://srv'), isA<SignInSucceeded>());
      expect((await _prefs()).containsKey(KnownServers.prefsKey), isTrue);
    });

    test('stays valid when the list cannot be written', () async {
      final prefs = _ListUnwritable(await _prefs());
      final c = _scope(preferences: prefs);
      expect(await _signInTo(c, 'https://srv'), isA<SignInSucceeded>());
      expect((await _store.read())?.sessionToken, 'secret-token');
      expect(prefs.refused, 1);
    });
  });
}

/// A sign-in to another server than the bound one, held for the reset.
Future<void> _holdSwitch(ProviderContainer c) async {
  await ServerBindingRepository(
    _db,
  ).ensureBinding('https://old', userId: 7, instanceId: 'inst-1');
  _instanceId = 'inst-2';
  expect(await _signInTo(c, 'https://new'), isA<SignInDifferentServer>());
}

void _resetTests() {
  group('a reset', () {
    test('keeps the list and removes every other preference', () async {
      final c = _scope();
      await c.read(knownServersProvider).record('https://a');
      await (await _prefs()).setString('settings.x', 'A');
      await c.read(localResetServiceProvider).reset();
      expect((await _prefs()).getKeys(), {KnownServers.prefsKey});
      expect(await _addresses(c), ['https://a']);
    });

    test('that was confirmed for another server puts it on top, after the '
        'wipe', () async {
      final c = _scope();
      await c.read(knownServersProvider).record('https://old');
      await _holdSwitch(c);
      expect(await _addresses(c), ['https://old'], reason: 'still held');
      expect(
        await c.read(sessionServiceProvider).confirmPendingSignIn(),
        isNull,
      );
      expect(await _addresses(c), ['https://new', 'https://old']);
    });

    test('that was confirmed keeps the sign-in when the list cannot be '
        'written', () async {
      final prefs = _ListUnwritable(await _prefs());
      final c = _scope(preferences: prefs);
      await _holdSwitch(c);
      expect(
        await c.read(sessionServiceProvider).confirmPendingSignIn(),
        isNull,
      );
      expect((await _store.read())?.sessionToken, 'secret-token');
      expect(
        (await ServerBindingRepository(_db).current())?.instanceId,
        'inst-2',
      );
      expect(prefs.refused, 1);
    });
  });
}
