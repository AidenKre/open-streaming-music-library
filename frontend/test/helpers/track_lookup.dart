import 'dart:async';
import 'dart:convert';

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
