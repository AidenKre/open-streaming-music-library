// The pre-session `/app/info` probe returns the server's `instance_id` AND
// its `auth.version`, so `connect` can reject a server without accounts. Read
// straight from `/app/info`, no typed feature-block parser. A
// missing block is unknown (null), never 0; a mistyped one is an error.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/server_identity_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

ServerIdentityApi _api(Object body) => ServerIdentityApi(
  api: testApiClient(
    'http://srv:1',
    MockClient((request) async {
      expect(request.url.path, '/app/info');
      return http.Response(jsonEncode(body), 200);
    }),
  ),
);

void main() {
  _signupTests();
  test('a server reports its instance id and auth version 1', () async {
    final identity = await _api({
      'server': {'instance_id': 'inst-1'},
      'auth': {'version': 1, 'signup_enabled': true},
    }).fetch();
    expect(identity.instanceId, 'inst-1');
    expect(identity.authVersion, 1);
  });

  test(
    'a pre-M server without the auth block has an unknown auth version',
    () async {
      final identity = await _api({
        'server': {'instance_id': 'inst-1'},
      }).fetch();
      expect(identity.instanceId, 'inst-1');
      expect(identity.authVersion, isNull);
    },
  );

  test('a future auth version is reported as is', () async {
    final identity = await _api({
      'server': {'instance_id': 'inst-1'},
      'auth': {'version': 2},
    }).fetch();
    expect(identity.authVersion, 2);
  });

  test('the breaking change count is read from the server block', () async {
    for (final count in [0, 1, 7]) {
      final identity = await _api({
        'server': {'instance_id': 'inst-1', 'breaking_change_count': count},
      }).fetch();
      expect(identity.breakingChangeCount, count);
    }
  });

  test('a missing or unreadable breaking change count is unknown', () async {
    for (final server in <Map<String, Object?>>[
      {},
      for (final bad in [null, '2', 2.5, -1, true, <int>[], <String, int>{}])
        {'breaking_change_count': bad},
    ]) {
      final identity = await _api({
        'server': {'instance_id': 'inst-1', ...server},
      }).fetch();
      expect(identity.instanceId, 'inst-1', reason: '$server');
      expect(identity.breakingChangeCount, isNull, reason: '$server');
    }
  });

  test('a mistyped auth block is an error, not a version', () async {
    for (final auth in [
      {'version': '1'},
      {'version': 1.5},
      'v1',
      {'signup_enabled': true},
    ]) {
      await expectLater(
        _api({
          'server': {'instance_id': 'inst-1'},
          'auth': auth,
        }).fetch(),
        throwsA(isA<FormatException>()),
        reason: '$auth',
      );
    }
  });
}

void _signupTests() {
  test('whether accounts can be created is read, also without a server '
      'block', () async {
    for (final enabled in [true, false]) {
      final auth = {'version': 1, 'signup_enabled': enabled};
      final identity = await _api({
        'server': {'instance_id': 'inst-1'},
        'auth': auth,
      }).fetch();
      expect(identity.signupEnabled, enabled);
      expect((await _api({'auth': auth}).fetch()).signupEnabled, enabled);
    }
  });

  test('a server that does not say whether accounts can be created gives '
      'unknown', () async {
    for (final info in <Map<String, Object?>>[
      {},
      {'auth': 'v1'},
      {
        'auth': {'version': 1},
      },
      {
        'auth': {'version': 1, 'signup_enabled': null},
      },
      {
        'auth': {'version': 1, 'signup_enabled': 'false'},
      },
      {
        'auth': {'version': 1, 'signup_enabled': 0},
      },
    ]) {
      // Without a server block, so that no other rule reads the auth block.
      final identity = await _api(info).fetch();
      expect(identity.signupEnabled, isNull, reason: '$info');
    }
  });
}
