import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  _bodyAbortTests();
  _lateAnswerTests();
}

void _bodyAbortTests() {
  test('an abort that the transport tells in the answer body is the abort of '
      'the upload, not a lost connection', () async {
    final abort = Completer<void>();
    final isRead = Completer<void>();
    late final StreamController<List<int>> answer;
    final client = testApiClient(
      'http://s',
      MockClient.streaming((request, body) async {
        await body.drain<void>();
        // As `IOClient`: from the moment the body is read, and at once.
        answer = StreamController<List<int>>(
          sync: true,
          onListen: () {
            unawaited(
              (request as http.Abortable).abortTrigger!.then(
                (_) => answer.addError(http.RequestAbortedException()),
              ),
            );
            isRead.complete();
          },
        );
        addTearDown(answer.close);
        return http.StreamedResponse(answer.stream, 200);
      }),
    );
    var offline = 0;
    client.addNetworkFailureListener(() => offline++);

    final result = client.putStream(
      ['x'],
      body: Stream.value([1]),
      length: 1,
      abortTrigger: abort.future,
    );
    await isRead.future;
    abort.complete();

    await expectLater(result, throwsA(isA<UploadTransferAborted>()));
    expect(offline, 0);
  });
}

void _lateAnswerTests() {
  test(
    'an answer that comes after the upload was aborted is closed',
    () async {
      final abort = Completer<void>();
      final isSent = Completer<void>();
      final answer = Completer<http.StreamedResponse>();
      final client = testApiClient(
        'http://s',
        MockClient.streaming((request, body) async {
          await body.drain<void>();
          isSent.complete();
          return answer.future;
        }),
      );

      final result = client.putStream(
        ['x'],
        body: Stream.value([1]),
        length: 1,
        abortTrigger: abort.future,
      );
      await isSent.future;
      abort.complete();
      await expectLater(result, throwsA(isA<UploadTransferAborted>()));
      final closed = Completer<void>();
      final late = StreamController<List<int>>(onCancel: closed.complete);
      addTearDown(late.close);
      answer.complete(http.StreamedResponse(late.stream, 200));

      await expectLater(closed.future, completes);
    },
    timeout: const Timeout(Duration(seconds: 10)),
  );
}
