// LastfmApi, the client of /settings/integrations/lastfm.
//  * Every call goes through the bound client; an answer stamped by another
//    instance is never returned, the gate's different-server flow runs, and
//    nothing further is sent. How each call waits for the binding gate is in
//    gated_send_wait_bound_test.dart.
//  * Routes, methods and bodies exactly as the server built them.
//  * `connect` and `complete` get one attempt with a 45-second timeout, and a
//    timeout is not the device being offline: a failed connect or complete
//    never flips the app offline.
//  * Now Playing is one attempt, never retried, and a failure does
//    not flip the app offline (nothing is shown to the user).
//
// No real network: a scripted in-memory transport. Every value is made up.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/lastfm_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/lastfm_dtos.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:http/http.dart' as http;

import '../helpers/server_binding.dart';
import '../helpers/stamped_server.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

const _base = '/settings/integrations/lastfm';
const _key = '0123456789abcdef0123456789abcdef';
const _token = 'made-up-token';
const _authUrl = 'https://www.last.fm/api/auth/?api_key=$_key&token=$_token';
const _conn = 'c0ffee00-0000-4000-8000-000000000001';
const _track = '44444444-4444-4444-8444-444444444444';

Map<String, dynamic> _statusJson() => {
  'service': 'running',
  'state': 'enabled',
  'needs_reconnect': false,
  'account_name': 'listener_01',
  'connection_id': _conn,
  'approval_expires_at': null,
  'counts': {'pending': 1, 'sent': 2, 'ignored': 0, 'failed': 0, 'dropped': 0},
  'recent_problems': <dynamic>[],
  'last_success_at': 1800000000000,
};

/// A scripted server: records every request and answers with [answer],
/// stamped with [stamp]. [hang] never answers; [fail] throws a transport
/// error.
class _Server extends http.BaseClient {
  String? stamp = boundInstance;
  (int, Object?) Function(String method, Uri url) answer = (_, _) =>
      (200, _statusJson());
  bool hang = false;
  bool fail = false;
  final requests = <({String method, Uri url, String body})>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bytes = await request.finalize().toBytes();
    requests.add((
      method: request.method,
      url: request.url,
      body: utf8.decode(bytes),
    ));
    if (hang) return Completer<http.StreamedResponse>().future;
    if (fail) throw http.ClientException('connection refused');
    final (status, json) = answer(request.method, request.url);
    return http.StreamedResponse(
      Stream.value(json == null ? <int>[] : utf8.encode(jsonEncode(json))),
      status,
      headers: {
        'content-type': 'application/json',
        'x-server-instance-id': ?stamp,
      },
    );
  }
}

(int, Object?) _answerFor(String name) => switch (name) {
  'status' => (200, _statusJson()),
  'connect' => (
    200,
    {'authorization_url': _authUrl, 'expires_at': 1800000600000},
  ),
  'complete' => (
    200,
    {
      'connection_id': _conn,
      'account_name': 'listener_01',
      'state': 'connected_disabled',
    },
  ),
  'enable' => (200, {'connection_id': _conn, 'state': 'enabled'}),
  'disconnect' => (204, null),
  _ => (202, null), // nowPlaying
};

Map<String, dynamic> _error(String code, {bool retryable = false}) => {
  'detail': {'error': code, 'message': 'x', 'retryable': retryable},
};

void main() {
  late AppDatabase db;
  late ControlledGate controlled;
  late _Server server;
  late ApiClient plain;
  late LastfmApi api;
  late int offline;

  Future<void> verify() async {
    await verifyGate(controlled, url: 'http://s', instanceId: boundInstance);
    expect(controlled.gate.state, isA<BindingVerified>());
  }

  Future<void> openRig() async {
    db = testDatabase(closeAtEnd: false);
    await seedTestBinding(db, baseUrl: 'http://s', instanceId: boundInstance);
    controlled = ControlledGate(db);
    server = _Server();
    offline = 0;
    plain = testApiClient('http://s', server)
      ..addNetworkFailureListener(() => offline++);
    api = LastfmApi(
      api: plain.withInstanceCheck(ServerBindingRepository(db).checkServedBy),
      gate: controlled.gate,
    );
  }

  Future<void> closeRig() async {
    controlled.dispose();
    await db.close();
  }

  Map<String, Future<Object?> Function()> calls() => {
    'status': () => api.status(),
    'connect': () => api.connect(),
    'complete': () => api.complete(),
    'enable': () => api.enable(_conn),
    'disconnect': () => api.disconnect(),
    'nowPlaying': () => api.nowPlaying(_track),
  };

  group('with a database', () {
    setUp(openRig);
    tearDown(closeRig);

    group('routes and bodies', () {
      setUp(verify);

      test('status GETs the route and parses the body', () async {
        final s = await api.status();
        final r = server.requests.single;
        expect(r.method, 'GET');
        expect(r.url.path, _base);
        expect(r.url.query, isEmpty);
        expect(s.state, LastfmAccountState.enabled);
        expect(s.connectionId, _conn);
        expect(s.counts.sent, 2);
      });

      test('connect POSTs {} and returns the validated URL', () async {
        server.answer = (_, _) => _answerFor('connect');
        final a = await api.connect();
        final r = server.requests.single;
        expect(r.method, 'POST');
        expect(r.url.path, '$_base/connect');
        expect(jsonDecode(r.body), <String, Object?>{});
        expect(a!.url.uri.queryParameters['token'], _token);
        expect(a.expiresAt, 1800000600000);
      });

      test(
        'connect: an answer whose URL fails the validator is null',
        () async {
          server.answer = (_, _) => (
            200,
            {
              'authorization_url':
                  'https://evil.example/api/auth/?api_key=$_key&token=$_token',
              'expires_at': 1,
            },
          );
          expect(await api.connect(), isNull);
        },
      );

      test('complete POSTs {} and parses the binding', () async {
        server.answer = (_, _) => _answerFor('complete');
        final c = await api.complete();
        final r = server.requests.single;
        expect(r.method, 'POST');
        expect(r.url.path, '$_base/complete');
        expect(jsonDecode(r.body), <String, Object?>{});
        expect(c!.connectionId, _conn);
        expect(c.accountName, 'listener_01');
        expect(c.state, LastfmAccountState.connectedDisabled);
      });

      test('complete: a malformed 200 answer is null', () async {
        server.answer = (_, _) => (200, {'connection_id': _conn});
        expect(await api.complete(), isNull);
      });

      test('enable POSTs exactly {connection_id}', () async {
        server.answer = (_, _) => _answerFor('enable');
        await api.enable(_conn);
        final r = server.requests.single;
        expect(r.method, 'POST');
        expect(r.url.path, '$_base/enable');
        expect(jsonDecode(r.body), {'connection_id': _conn});
      });

      test('disconnect DELETEs the route; 204 is success', () async {
        server.answer = (_, _) => _answerFor('disconnect');
        await api.disconnect();
        final r = server.requests.single;
        expect(r.method, 'DELETE');
        expect(r.url.path, _base);
      });

      test('nowPlaying POSTs exactly {track_uuid}; 202 is success', () async {
        server.answer = (_, _) => _answerFor('nowPlaying');
        await api.nowPlaying(_track);
        final r = server.requests.single;
        expect(r.method, 'POST');
        expect(r.url.path, '$_base/now-playing');
        expect(jsonDecode(r.body), {'track_uuid': _track});
      });

      test('a server error keeps its code (each route)', () async {
        final cases = {
          'connect': (429, 'lastfm_too_soon'),
          'complete': (410, 'lastfm_approval_expired'),
          'enable': (409, 'lastfm_connection_changed'),
          'nowPlaying': (403, 'lastfm_disabled'),
        };
        for (final e in cases.entries) {
          server.answer = (_, _) => (e.value.$1, _error(e.value.$2));
          await expectLater(
            calls()[e.key]!(),
            throwsA(
              isA<ApiException>()
                  .having((x) => x.statusCode, 'status', e.value.$1)
                  .having((x) => x.errorCode, 'code', e.value.$2),
            ),
            reason: e.key,
          );
        }
      });
    });

    group('one attempt; no offline flip', () {
      setUp(verify);

      for (final name in ['connect', 'complete', 'enable', 'nowPlaying']) {
        test('$name: a 503 is not resent', () async {
          server.answer = (_, _) =>
              (503, _error('lastfm_unavailable', retryable: true));
          await expectLater(calls()[name]!(), throwsA(isA<ApiException>()));
          expect(server.requests, hasLength(1));
        });
      }

      for (final name in ['connect', 'complete', 'nowPlaying']) {
        test(
          '$name: a transport failure is one attempt and not "offline"',
          () async {
            server.fail = true;
            await expectLater(
              calls()[name]!(),
              throwsA(isA<NetworkException>()),
            );
            expect(server.requests, hasLength(1));
            expect(offline, 0);
          },
        );
      }
    });

    group('another server answers', () {
      setUp(verify);

      for (final name in calls().keys) {
        test('$name: the answer is not returned and the gate blocks', () async {
          server.stamp = otherInstance;
          server.answer = (_, _) => _answerFor(name);

          await expectLater(
            calls()[name]!(),
            throwsA(isA<ServerInstanceChangedException>()),
          );
          expect(controlled.gate.state, isA<BindingDifferentServer>());

          final sent = server.requests.length;
          unawaited(
            api.status().then<Object?>((_) => null, onError: (_) => null),
          );
          await pumpEventQueue();
          expect(server.requests.length, sent);
        });
      }
    });

    test(
      'lastfmApiProvider uses the bound client and the scope gate',
      () async {
        final c = testContainer(
          db: db,
          api: testApiClient('http://s', server),
          gate: controlled.gate,
        );
        await verify();
        server.stamp = otherInstance;

        await expectLater(
          c.read(lastfmApiProvider).status(),
          throwsA(isA<ServerInstanceChangedException>()),
        );
        expect(controlled.gate.state, isA<BindingDifferentServer>());
      },
    );
  });

  // One attempt with a 45-second timeout (not the client's 10 s
  // default), and a timeout is not "offline". Fake time.
  for (final name in ['connect', 'complete']) {
    testWidgets('$name waits 45 s, then times out without going offline', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await openRig();
        await verify();
      });
      server.hang = true;

      Object? error;
      var done = false;
      unawaited(
        calls()[name]!().then<void>(
          (_) => done = true,
          onError: (Object e) {
            error = e;
            done = true;
          },
        ),
      );
      await tester.pump(const Duration(seconds: 44));
      expect(done, isFalse, reason: 'still waiting after 44 s');

      await tester.pump(const Duration(seconds: 2));
      expect(done, isTrue);
      expect(
        error,
        isA<NetworkException>().having(
          (e) => e.cause,
          'cause',
          isA<TimeoutException>(),
        ),
      );
      expect(server.requests, hasLength(1));
      expect(offline, 0);

      await tester.runAsync(closeRig);
    });
  }
}
