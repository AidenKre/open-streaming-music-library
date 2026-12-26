import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/server_answer.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Holds each request back until the test answers, and ignores an abort.
class _HeldClient extends http.BaseClient {
  final requests = <http.BaseRequest>[];
  final answer = Completer<http.StreamedResponse>();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request);
    return answer.future;
  }

  /// Whether the abort trigger of the one request has completed.
  Future<void> get aborted => (requests.single as http.Abortable).abortTrigger!;

  /// Answers now; completes when the body of the answer is cancelled.
  Future<void> answerAndAwaitClose() {
    final closed = Completer<void>();
    final body = StreamController<List<int>>(onCancel: closed.complete);
    addTearDown(() => body.close().ignore());
    answer.complete(http.StreamedResponse(body.stream, 200));
    return closed.future;
  }
}

final _uri = Uri.parse('http://s/x');
const _limit = Duration(seconds: 10);

void main() {
  _openTests();
  _readTests();
}

void _openTests() {
  test('the request leaves with its method, headers and body', () async {
    late http.Request sent;
    final answer = await openAnswer(
      MockClient((request) async {
        sent = request;
        return http.Response('', 204);
      }),
      'POST',
      _uri,
      headers: {'Content-Type': 'application/json'},
      body: '{"a":1}',
      silenceLimit: _limit,
    );

    expect(answer.statusCode, 204);
    expect(sent.method, 'POST');
    expect(sent.url, _uri);
    expect(sent.headers['Content-Type'], 'application/json');
    expect(sent.body, '{"a":1}');
  });

  testWidgets('no answer within the limit ends the request, and a later '
      'answer is closed', (tester) async {
    final client = _HeldClient();
    Object? error;
    var isAborted = false;
    unawaited(
      openAnswer(
        client,
        'GET',
        _uri,
        silenceLimit: _limit,
      ).then<void>((_) {}, onError: (Object e) => error = e),
    );
    unawaited(client.aborted.then((_) => isAborted = true));

    await tester.pump(const Duration(seconds: 9));
    expect(error, isNull);
    await tester.pump(const Duration(seconds: 1));

    expect(error, isA<TimeoutException>());
    expect(isAborted, isTrue);
    await client.answerAndAwaitClose();
  });

  test('an abort ends the wait at a client that ignores it', () async {
    final client = _HeldClient();
    final abort = Completer<void>();
    final result = openAnswer(
      client,
      'GET',
      _uri,
      silenceLimit: _limit,
      abortTrigger: abort.future,
    );

    abort.complete();

    await expectLater(result, throwsA(isA<http.RequestAbortedException>()));
    await client.answerAndAwaitClose();
  });

  test('an abort after the answer reaches the request', () async {
    final client = _HeldClient()
      ..answer.complete(http.StreamedResponse(const Stream.empty(), 200));
    final abort = Completer<void>();
    await openAnswer(
      client,
      'GET',
      _uri,
      silenceLimit: _limit,
      abortTrigger: abort.future,
    );

    abort.complete();

    await expectLater(client.aborted, completes);
  });
}

void _readTests() {
  testWidgets('a body may take any time as long as it never stops for the '
      'limit, and is closed when it does', (tester) async {
    var isClosed = false;
    final body = StreamController<List<int>>(onCancel: () => isClosed = true);
    addTearDown(() => body.close().ignore());
    Object? error;
    unawaited(
      readAnswer(
        http.StreamedResponse(body.stream, 200),
        silenceLimit: _limit,
      ).then<void>((_) {}, onError: (Object e) => error = e),
    );

    for (var part = 0; part < 4; part++) {
      body.add(utf8.encode('x'));
      await tester.pump(const Duration(seconds: 9));
    }
    expect(error, isNull);
    await tester.pump(const Duration(seconds: 1));

    expect(error, isA<TimeoutException>());
    expect(isClosed, isTrue);
  });
}
