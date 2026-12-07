import 'package:flutter_test/flutter_test.dart';

import 'answer_keys.dart';

void main() {
  test('a busy body built by hand has the listed keys', () {
    expectAnswerKeys('database_busy', {
      'error': 'database_busy',
      'message': 'The server is busy. Try again in a moment.',
      'retryable': true,
      'retry_after_s': 1,
    });
  });

  test('a renamed field fails', () {
    expect(
      () => expectAnswerKeys('database_busy', {
        'error': 'database_busy',
        'message': 'The server is busy. Try again in a moment.',
        'retryable': true,
        'retryAfter': 1,
      }),
      throwsA(isA<TestFailure>()),
    );
  });

  test('an answer with no entry fails', () {
    expect(
      () => expectAnswerKeys('no_such_answer', {'error': 'x'}),
      throwsA(isA<TestFailure>()),
    );
  });
}
