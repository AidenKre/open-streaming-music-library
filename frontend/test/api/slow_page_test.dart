import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  _slowTests();
  _silentTests();
}

/// A page of one deleted track, cut into six parts.
List<List<int>> _parts() {
  final bytes = utf8.encode(
    jsonEncode({
      'changes': [
        {'type': 'delete', 'revision': 4, 'uuid_id': 'u1', 'track': null},
      ],
      'nextCursor': null,
      'latestRevision': 4,
    }),
  );
  final size = (bytes.length / 6).ceil();
  return [
    for (var at = 0; at < bytes.length; at += size)
      bytes.sublist(at, (at + size).clamp(0, bytes.length)),
  ];
}

void _slowTests() {
  testWidgets('a page that takes 30 seconds, with data all along, is taken '
      'over', (tester) async {
    final bodies = <StreamController<List<int>>>[];
    final api = testApiClient(
      'http://s',
      MockClient.streaming((request, _) async {
        bodies.add(StreamController<List<int>>());
        return http.StreamedResponse(bodies.last.stream, 200);
      }),
    );
    var offline = 0;
    api.addNetworkFailureListener(() => offline++);

    final page = TracksApi(api: api).getChangesPage();
    await tester.pump();
    for (final part in _parts()) {
      await tester.pump(const Duration(seconds: 6));
      expect(bodies, hasLength(1));
      bodies.single.add(part);
    }
    unawaited(bodies.single.close());
    await tester.pump();

    expect((await page).changes.single.uuidId, 'u1');
    expect(offline, 0);
  });
}

void _silentTests() {
  testWidgets('a page that stops for ten seconds is closed and asked again, '
      'and the third silence is a lost connection', (tester) async {
    var requests = 0;
    var closed = 0;
    final api = testApiClient(
      'http://s',
      MockClient.streaming((request, _) async {
        requests++;
        final body = StreamController<List<int>>(onCancel: () => closed++);
        addTearDown(() => body.close().ignore());
        body.add(_parts().first);
        return http.StreamedResponse(body.stream, 200);
      }),
    );
    var offline = 0;
    api.addNetworkFailureListener(() => offline++);
    Object? error;
    unawaited(
      TracksApi(
        api: api,
      ).getChangesPage().then<void>((_) {}, onError: (Object e) => error = e),
    );

    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    expect((requests, closed), (2, 1));
    await tester.pump(const Duration(seconds: 10));
    await tester.pump(const Duration(seconds: 10));

    expect((requests, closed, offline), (3, 3, 1));
    expect(error, isA<NetworkException>());
  });
}
