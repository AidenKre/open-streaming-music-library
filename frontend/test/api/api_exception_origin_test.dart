// Who sent an error answer: the music server puts its identity on each of its
// answers, and a proxy in front of it does not.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';

const _music = {'x-server-instance-id': 'inst-1'};

Future<ApiException> _errorOf(int status, Map<String, String> headers) async {
  final api = testApiClient(
    'http://s',
    MockClient(
      (_) async => Response('{"detail":"gone"}', status, headers: headers),
    ),
  );
  try {
    await api.getJson(['tracks', 'a']);
  } on ApiException catch (e) {
    return e;
  }
  fail('$status is no error');
}

void main() {
  test('only the music server itself can say that something is gone', () async {
    for (final (status, headers, isGone) in [
      (404, _music, true),
      (410, _music, true),
      (404, <String, String>{}, false),
      (410, {'x-server-instance-id': ' '}, false),
      (409, _music, false),
      (503, _music, false),
    ]) {
      final e = await _errorOf(status, headers);
      expect(e.isGoneOnServer, isGone, reason: '$status $headers');
      expect(e.servedBy, headers == _music ? 'inst-1' : null);
    }
  });
}
