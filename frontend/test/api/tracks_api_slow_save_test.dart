// A save the server needs long for is one save, not an app that is offline.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:http/http.dart';
import 'package:http/testing.dart';

void main() {
  testWidgets('a save that the server answers after 15 seconds is sent once, '
      'and the app is not taken for offline', (tester) async {
    var requests = 0;
    var failures = 0;
    final client = testApiClient(
      'http://localhost:8000',
      MockClient((req) async {
        requests++;
        await Future<void>.delayed(const Duration(seconds: 15));
        return Response(jsonEncode({'uuid_id': 'u', 'revision': 2}), 200);
      }),
    )..addNetworkFailureListener(() => failures++);

    Object? answer;
    unawaited(
      TracksApi(api: client)
          .patchTrack('u', {'title': 'X'})
          .then((value) => answer = value, onError: (Object e) => answer = e),
    );
    // Past every attempt and wait of the ordinary policy.
    for (var second = 0; second < 90; second++) {
      await tester.pump(const Duration(seconds: 1));
    }

    expect(answer, {'uuid_id': 'u', 'revision': 2});
    expect((requests, failures), (1, 0));
  });

  testWidgets('a save that gets no answer is not sent again at once, and the '
      'server is taken for unreachable', (tester) async {
    var requests = 0;
    var failures = 0;
    final client = testApiClient(
      'http://localhost:8000',
      MockClient((req) {
        requests++;
        return Completer<Response>().future;
      }),
    )..addNetworkFailureListener(() => failures++);

    Object? answer;
    unawaited(
      TracksApi(api: client)
          .patchTrack('u', {'title': 'X'})
          .then((value) => answer = value, onError: (Object e) => answer = e),
    );
    // Past the silence limit of three attempts.
    for (var second = 0; second < 100; second++) {
      await tester.pump(const Duration(seconds: 1));
    }

    expect((requests, failures), (1, 1));
    expect(answer, isA<NetworkException>());
  });
}
