import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// The server's answer to the lookup of many tracks with [body]: [one] says
/// what it has of each. A track that is gone is left out, and any other
/// refusal answers the whole lookup.
Future<(int, Object?)> answerLookup(
  String body,
  FutureOr<(int, Object?)> Function(String uuid) one,
) async {
  final tracks = <Object?>[];
  for (final uuid in (jsonDecode(body) as Map)['uuid_ids'] as List) {
    final (status, answer) = await one(uuid as String);
    if (status == 200) {
      tracks.add(answer);
    } else if (status != 404 && status != 410) {
      return (status, answer);
    }
  }
  return (200, {'tracks': tracks});
}

/// A [MockClient] whose [handler] answers for single tracks: a lookup of many
/// is answered with what it says to the request for each of them.
MockClient lookupClient(
  Future<http.Response> Function(http.Request request) handler,
) => MockClient((request) async {
  if (request.url.path != '/tracks/lookup') return handler(request);
  var headers = const <String, String>{};
  final (status, body) = await answerLookup(request.body, (uuid) async {
    final url = request.url.resolve('/tracks/$uuid');
    final answer = await handler(http.Request('GET', url));
    headers = answer.headers;
    return (
      answer.statusCode,
      answer.statusCode == 200 ? jsonDecode(answer.body) : answer.body,
    );
  });
  return http.Response(
    body is String ? body : jsonEncode(body),
    status,
    headers: {...headers, 'content-type': 'application/json'},
  );
});
