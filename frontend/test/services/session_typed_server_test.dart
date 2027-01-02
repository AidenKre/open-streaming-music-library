// Asking a typed address for its public information: the address rule decides
// what is asked, and nothing on the device changes.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/server_answer.dart';
import 'package:frontend/models/breaking_change_count.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/session/app_update_check.dart';
import 'package:frontend/services/session_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/devices.dart';
import '../helpers/fake_clock.dart';
import '../helpers/osml_answers.dart';
import '../helpers/session_parts.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

late AppDatabase _db;
late FakeClock _clock;
late List<String> _requests;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _db = testDatabase();
    _clock = FakeClock();
    _requests = [];
  });

  _answerTests();
  _addressTests();
  _nothingChangesTests();
}

/// A server that takes 40 ms to answer.
http.Response _info([Map<String, Object?> auth = const {}]) {
  _clock.advance(const Duration(milliseconds: 40));
  return http.Response(
    jsonEncode(
      appInfoBody(
        instanceId: 'inst-1',
        server: {'breaking_change_count': breakingChangeCount + 1},
        auth: {'version': 1, ...auth},
      ),
    ),
    200,
  );
}

ProviderContainer _scope(
  http.Response Function(http.Request request) answer, {
  Capabilities device = iPhoneDevice,
}) {
  final transport = MockClient((request) async {
    _requests.add('${request.method} ${request.url}');
    return answer(request);
  });
  return testContainer(
    db: _db,
    clock: _clock,
    overrides: [
      ...sessionApiOverrides(
        authenticated: testApiClient('', transport),
        unauthenticated: (url) => testApiClient(url, transport),
      ),
      capabilitiesProvider.overrideWithValue(device),
    ],
  );
}

Future<ServerAnswer?> _ask(ProviderContainer c, String typed) =>
    c.read(sessionServiceProvider).askServer(typed);

void _answerTests() {
  group('a server that answers', () {
    test('is timed and says whether accounts can be created', () async {
      for (final enabled in [true, false]) {
        final c = _scope((_) => _info({'signup_enabled': enabled}));
        expect(
          await _ask(c, 'https://srv'),
          ServerAnswered(
            const Duration(milliseconds: 40),
            signupEnabled: enabled,
          ),
        );
      }
    });

    test(
      'but does not say whether accounts can be created gives unknown',
      () async {
        final answer = await _ask(_scope((_) => _info()), 'https://srv');
        expect((answer! as ServerAnswered).signupEnabled, isNull);
      },
    );
  });
}

void _addressTests() {
  group('the address', () {
    test('typed without a scheme is asked once, over https', () async {
      expect(
        await _ask(_scope((_) => _info()), ' Srv/ '),
        isA<ServerAnswered>(),
      );
      expect(_requests, ['GET https://srv/app/info']);
    });

    test('that the rule refuses is never asked', () async {
      final c = _scope((_) => _info());
      for (final typed in ['http://music.example.com', '', 'https://']) {
        expect(await _ask(c, typed), isNull, reason: typed);
      }
      expect(_requests, isEmpty);
    });

    test('without a scheme is asked over http where allowed, when https does '
        'not connect, and only that attempt is timed', () async {
      final c = _scope((request) {
        if (request.url.isScheme('https')) {
          _clock.advance(const Duration(seconds: 5));
          throw const SocketException('Connection refused');
        }
        return _info();
      }, device: linuxDevice);
      expect(
        await _ask(c, 'srv'),
        const ServerAnswered(Duration(milliseconds: 40), signupEnabled: null),
      );
      expect(_requests, [
        'GET https://srv/app/info',
        'GET http://srv/app/info',
      ]);
    });

    test('that answers with something else is silent and not asked again over '
        'http', () async {
      for (final response in [
        http.Response('{"detail":"Not Found"}', 404),
        http.Response('<html></html>', 200),
        http.Response('', 301, headers: {'location': 'https://other/app/info'}),
      ]) {
        _requests.clear();
        final c = _scope((_) => response, device: linuxDevice);
        expect(await _ask(c, 'srv'), const ServerSilent());
        expect(_requests, ['GET https://srv/app/info']);
      }
    });

    test('that passes on to the same host is followed', () async {
      final c = _scope(
        (request) => request.url.isScheme('http')
            ? http.Response(
                '',
                308,
                headers: {'location': 'https://localhost/app/info'},
              )
            : _info(),
      );
      expect(await _ask(c, 'http://localhost'), isA<ServerAnswered>());
    });
  });
}

void _nothingChangesTests() {
  group('asking', () {
    test('saves nothing, binds nothing and asks for no update', () async {
      final c = _scope((_) => _info());
      expect(await _ask(c, 'https://srv'), isA<ServerAnswered>());
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      expect(await ServerBindingRepository(_db).current(), isNull);
      expect(c.read(updateNeededProvider), UpdateNeeded.none);
    });

    test('a server that cannot be reached is silent and does not set the app '
        'offline', () async {
      final c = _scope(
        (_) => throw const SocketException('Connection refused'),
      );
      expect(await _ask(c, 'https://srv'), const ServerSilent());
      expect(c.read(offlineModeProvider), isFalse);
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    });
  });
}
