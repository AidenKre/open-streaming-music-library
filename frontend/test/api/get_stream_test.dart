import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _OtherServer implements Exception {
  const _OtherServer();
}

final _uri = Uri.parse('http://s/x');

void main() {
  _refusedAnswerTests();
  _retryPauseTests();
}

void _refusedAnswerTests() {
  test('an answer that the stamp check refuses is closed unread', () async {
    var isClosed = false;
    final body = StreamController<List<int>>(onCancel: () => isClosed = true);
    addTearDown(() => body.close().ignore());
    final api = testApiClient(
      'http://s',
      MockClient.streaming(
        (_, _) async => http.StreamedResponse(
          body.stream,
          200,
          headers: {'x-server-instance-id': 'another'},
        ),
      ),
    ).withInstanceCheck((_) async => throw const _OtherServer());

    await expectLater(api.getStream(_uri), throwsA(isA<_OtherServer>()));

    expect(isClosed, isTrue);
  });

  testWidgets('a refusal whose body stops is closed after the limit and asked '
      'again', (tester) async {
    var requests = 0;
    var closed = 0;
    final api = testApiClient(
      'http://s',
      MockClient.streaming((_, _) async {
        requests++;
        final body = StreamController<List<int>>(onCancel: () => closed++);
        addTearDown(() => body.close().ignore());
        return http.StreamedResponse(body.stream, 503);
      }),
    );
    Object? error;
    unawaited(
      api.getStream(_uri).then<void>((_) {}, onError: (Object e) => error = e),
    );

    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    expect((requests, closed), (2, 1));
    await tester.pump(const Duration(seconds: 10));
    await tester.pump(const Duration(seconds: 10));

    expect((requests, closed), (3, 3));
    expect(error, isA<NetworkException>());
  });
}

void _retryPauseTests() {
  test('an abort in the pause between two attempts ends the call at once, and '
      'no other request is sent', () async {
    var requests = 0;
    final pausing = Completer<void>();
    final pause = Completer<void>();
    addTearDown(pause.complete);
    final api =
        testApiClient(
          'http://s',
          MockClient.streaming((_, _) async {
            requests++;
            return http.StreamedResponse(
              const Stream.empty(),
              503,
              headers: {'retry-after': '5'},
            );
          }),
        )..setDelayFnForTest((_) {
          pausing.complete();
          return pause.future;
        });
    final abort = Completer<void>();
    final answer = api.getStream(_uri, abortTrigger: abort.future);
    final ended = expectLater(
      answer,
      throwsA(isA<http.RequestAbortedException>()),
    );
    await pausing.future;

    abort.complete();
    await ended;

    expect(requests, 1);
  }, timeout: const Timeout(Duration(seconds: 10)));
}
