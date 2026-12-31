// Which address a connect asks, and which one it keeps.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/api/no_redirect_client.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/session_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';

typedef _Server = http.Response Function(http.Request request);

/// An OSML server whose routes start at [path]; it refuses every sign-in.
_Server _osml([String path = '']) =>
    (request) => switch (request.url.path.replaceFirst(path, '')) {
      '' || '/' => http.Response('{"message":"Healthy"}', 200),
      '/app/info' => http.Response(
        '{"server":{"instance_id":"inst-1"},"auth":{"version":1}}',
        200,
      ),
      '/auth/login' => http.Response('{"detail":"Wrong password."}', 401),
      _ => http.Response('{"detail":"Not Found"}', 404),
    };

_Server _redirectTo(String target, {int code = 308}) =>
    (_) => http.Response('', code, headers: {'location': target});

/// Passes every path on to the same path of [origin].
_Server _passesOnTo(String origin, {int code = 308}) =>
    (request) => _redirectTo('$origin${request.url.path}', code: code)(request);

/// The servers of a network, by origin, behind the app's transport. As the
/// devices' own one does, it follows the redirect of a GET unless the request
/// says not to.
class _Network {
  _Network(this.servers);

  final Map<String, _Server> servers;

  /// Every request that left the app, the followed ones too.
  final asked = <String>[];

  late final client = NoRedirectClient(MockClient(_answer));

  Future<http.Response> _answer(http.Request request) async {
    var at = request;
    for (var hops = 0; hops <= request.maxRedirects; hops++) {
      asked.add('${at.method} ${at.url}');
      final server = servers[at.url.origin];
      if (server == null) {
        throw at.url.scheme == 'https'
            ? const HandshakeException('wrong version number')
            : const SocketException('Connection refused');
      }
      final answer = server(at);
      final target = answer.headers['location'];
      if (target == null || !at.followRedirects || at.method != 'GET') {
        return answer;
      }
      at = http.Request('GET', at.url.resolve(target));
    }
    throw http.ClientException('Redirect limit exceeded', request.url);
  }
}

Future<String?> _savedAddress() async =>
    (await SharedPreferences.getInstance()).getString('serverUrl');

/// A session of its own on [network], with nothing saved. With [boundTo] the
/// device keeps the data of that server. [log] takes the session log's lines.
Future<SessionService> _session(
  _Network network, {
  String? boundTo,
  List<String>? log,
}) async {
  SharedPreferences.setMockInitialValues({});
  final db = testDatabase();
  final gate = ControlledGate(db);
  addTearDown(gate.dispose);
  if (boundTo != null) {
    await ServerBindingRepository(
      db,
    ).ensureBinding('http://old', userId: 7, instanceId: boundTo);
  }
  final ProviderContainer scope = testContainer(
    db: db,
    gate: gate.gate,
    api: testApiClient('', MockClient((_) async => fail('not signed in'))),
    overrides: [
      unauthenticatedApiClientProvider.overrideWithValue(
        (url) => testApiClient(url, network.client),
      ),
      if (log != null) sessionEventLogProvider.overrideWithValue(log.add),
    ],
  );
  return scope.read(sessionServiceProvider);
}

Matcher _connectedTo(String address) =>
    isA<ConnectSucceeded>().having((o) => o.url, 'url', address);

Matcher _failedWith(String message) =>
    isA<ConnectFailed>().having((o) => o.message, 'message', message);

const _unreachable = 'Could not reach the server.';
const _noMusicServer =
    'No music server answered at this address. '
    'Check the address and the port.';

void main() {
  _addressWithoutScheme();
  _addressWithSlash();
  _redirectOnTheHost();
  _redirectCodes();
  _redirectElsewhere();
  _noMusicServerThere();
  _connectionLost();
}

void _noMusicServerThere() {
  group('no music server at the address', () {
    for (final (what, body, code, logged) in [
      ('a web page', '<html>Router</html>', 200, '200'),
      ("another app's JSON", '{"message":"Welcome"}', 200, 'unknown'),
      ('an empty answer', '', 200, 'unknown'),
      ('a 404', '{"detail":"Not Found"}', 404, '404'),
    ]) {
      test('$what gets the one sentence, and the log the status', () async {
        final network = _Network({
          'http://nas': (_) => http.Response(body, code),
        });
        final log = <String>[];
        final session = await _session(network, log: log);

        expect(
          await session.connect('http://nas'),
          _failedWith(_noMusicServer),
        );
        expect(log, [
          'Connect failed: reason=not_a_music_server status=$logged',
        ]);
        expect(network.asked, hasLength(1));
        expect(await _savedAddress(), isNull);
      });
    }
  });
}

void _connectionLost() {
  group('a connection that breaks after the first answer', () {
    test('is told as a server that could not be reached', () async {
      final network = _Network({
        'http://nas': (request) => request.url.path == '/app/info'
            ? throw const SocketException('Connection reset by peer')
            : _osml()(request),
      });
      final log = <String>[];
      final session = await _session(network, log: log);

      expect(await session.connect('http://nas'), _failedWith(_unreachable));
      expect(log, ['Connect failed: reason=unreachable']);
      expect(network.asked, hasLength(2));
      expect(await _savedAddress(), isNull);
    });
  });
}

void _addressWithoutScheme() {
  group('an address without a scheme', () {
    for (final typed in ['music.example.com', '192.168.1.20:8000']) {
      test('$typed is asked under https first', () async {
        final network = _Network({
          'https://$typed': _osml(),
          'http://$typed': _osml(),
        });
        final session = await _session(network);

        expect(await session.connect(typed), _connectedTo('https://$typed'));
        expect(await _savedAddress(), 'https://$typed');
        expect(network.asked, everyElement(startsWith('GET https://')));
      });

      test('$typed is asked under http when https does not answer', () async {
        final network = _Network({'http://$typed': _osml()});
        final session = await _session(network);

        expect(await session.connect(typed), _connectedTo('http://$typed'));
        expect(await _savedAddress(), 'http://$typed');
        expect(network.asked.take(2), [
          startsWith('GET https://$typed'),
          startsWith('GET http://$typed'),
        ]);
      });
    }

    test('that answers under neither is asked twice, and gets the sentence '
        'of a server that does not answer', () async {
      final network = _Network({});
      final session = await _session(network);

      expect(await session.connect('nas:8000'), _failedWith(_unreachable));
      expect(network.asked, hasLength(2));
      expect(await _savedAddress(), isNull);
    });

    test('is not asked under http when https answers with an error', () async {
      final network = _Network({
        'https://nas': (_) => http.Response('', 502),
        'http://nas': _osml(),
      });
      final session = await _session(network);

      expect(await session.connect('nas'), _failedWith(_noMusicServer));
      expect(network.asked, hasLength(1));
    });
  });
}

void _addressWithSlash() {
  group('one form of the address is kept', () {
    for (final (typed, kept) in [
      ('http://nas:8000/', 'http://nas:8000'),
      (' HTTP://NAS:8000// ', 'http://nas:8000'),
      ('http://nas:8000/osml/', 'http://nas:8000/osml'),
    ]) {
      test('"$typed" is $kept', () async {
        final path = Uri.parse(kept).path;
        final session = await _session(
          _Network({'http://nas:8000': _osml(path)}),
        );

        expect(await session.connect(typed), _connectedTo(kept));
        expect(await _savedAddress(), kept);
      });
    }

    test('also for the question about another server', () async {
      final session = await _session(
        _Network({'http://nas:8000': _osml()}),
        boundTo: 'inst-0',
      );

      expect(
        await session.connect('nas:8000/'),
        isA<ConnectDifferentServer>().having(
          (o) => o.url,
          'url',
          'http://nas:8000',
        ),
      );
    });
  });
}

void _redirectOnTheHost() {
  group('a server that passes on within its host', () {
    test('from http to https is kept as https, and a sign-in goes '
        'there', () async {
      final network = _Network({
        'http://music.example.com': _passesOnTo('https://music.example.com'),
        'https://music.example.com': _osml(),
      });
      final session = await _session(network);

      expect(
        await session.connect('http://music.example.com'),
        _connectedTo('https://music.example.com'),
      );
      expect(await _savedAddress(), 'https://music.example.com');

      network.asked.clear();
      await session.login('ada', 'pw');
      expect(network.asked, ['POST https://music.example.com/auth/login']);
    });

    test('to another port, and then to a slash at the end, is kept without '
        'the slash', () async {
      final network = _Network({
        'http://nas:8080': _passesOnTo('https://nas:8443'),
        'https://nas:8443': (request) => request.url.path == '/osml'
            ? _redirectTo('/osml/')(request)
            : _osml('/osml')(request),
      });
      final session = await _session(network);

      expect(
        await session.connect('http://nas:8080/osml'),
        _connectedTo('https://nas:8443/osml'),
      );
      expect(await _savedAddress(), 'https://nas:8443/osml');
    });

    test('without end does not answer', () async {
      final network = _Network({
        'https://nas': _redirectTo('/a'),
        'http://nas': _redirectTo('/b'),
      });
      final session = await _session(network);

      expect(await session.connect('nas'), _failedWith(_unreachable));
      expect(network.asked, contains('GET http://nas/b'));
      expect(await _savedAddress(), isNull);
    });
  });
}

void _redirectCodes() {
  group('a server that passes http on to https', () {
    for (final code in [301, 302, 303, 307, 308]) {
      test('with $code is kept as https', () async {
        final network = _Network({
          'http://nas': _passesOnTo('https://nas', code: code),
          'https://nas': _osml(),
        });
        final session = await _session(network);

        expect(
          await session.connect('http://nas'),
          _connectedTo('https://nas'),
        );
        expect(await _savedAddress(), 'https://nas');
      });
    }
  });
}

void _redirectElsewhere() {
  group('an address that passes on to', () {
    for (final (what, typed, target, named) in [
      (
        'another host',
        'http://nas',
        'https://nas.example.net/osml/?from=nas',
        'https://nas.example.net/osml',
      ),
      ('http, from https', 'https://nas', 'http://nas/', 'http://nas'),
    ]) {
      test('$what is not followed, and the app says so', () async {
        final network = _Network({
          typed: _redirectTo(target),
          Uri.parse(target).origin: _osml(Uri.parse(named).path),
        });
        final session = await _session(network);

        expect(
          await session.connect(typed),
          _failedWith(
            'This address passes on to another one: $named. '
            'If that is your server, enter it instead.',
          ),
        );
        expect(network.asked, hasLength(1));
        expect(await _savedAddress(), isNull);
      });
    }

    test('another host only for its identity is not followed '
        'either', () async {
      final network = _Network({
        'http://nas': (request) => request.url.path == '/app/info'
            ? _redirectTo('https://nas.example.net/app/info')(request)
            : _osml()(request),
        'https://nas.example.net': _osml(),
      });
      final session = await _session(network);

      expect(await session.connect('http://nas'), _failedWith(_noMusicServer));
      expect(network.asked, everyElement(startsWith('GET http://nas')));
      expect(await _savedAddress(), isNull);
    });
  });
}
