import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/retry_policy.dart';

void main() {
  group('RetryPolicy — defaults & presets', () {
    test('default constructor matches the documented standard policy', () {
      const p = RetryPolicy();
      expect(p.maxAttempts, 3);
      expect(p.perAttemptTimeout, const Duration(seconds: 10));
      expect(p.triggerOfflineHook, isTrue);
    });

    test('RetryPolicy.standard equals the default constructor', () {
      expect(RetryPolicy.standard, const RetryPolicy());
    });

    test('RetryPolicy.noRetry sets maxAttempts=1 and keeps other defaults', () {
      const p = RetryPolicy.noRetry;
      expect(p.maxAttempts, 1);
      expect(p.triggerOfflineHook, isTrue);
      expect(p.perAttemptTimeout, const Duration(seconds: 10));
    });

    test('assertion: maxAttempts must be >= 1', () {
      expect(() => RetryPolicy(maxAttempts: 0), throwsA(isA<AssertionError>()));
    });
  });

  _withoutTheOfflineSignal();
}

void _withoutTheOfflineSignal() {
  group('RetryPolicy — without the offline signal', () {
    test('keeps the attempts and the timeout of the policy', () {
      const policy = RetryPolicy(
        maxAttempts: 2,
        perAttemptTimeout: Duration(seconds: 25),
      );

      final silent = RetryPolicy.withoutOfflineHook(policy);

      expect(silent.triggerOfflineHook, isFalse);
      expect(silent.maxAttempts, 2);
      expect(silent.perAttemptTimeout, const Duration(seconds: 25));
    });
  });
}
