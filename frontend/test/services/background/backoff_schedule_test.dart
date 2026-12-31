// BackoffSchedule: one injectable pacing schedule for background passes.
// Exponential steps with jitter, reset on success, Retry-After honored, and
// distinct non-growing waits for offline / capability missing / permanent so
// none of them busy-loops.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/background/backoff_schedule.dart';

import '../../helpers/fixed_random.dart';

const _s = Duration(seconds: 1);

void main() {
  test('the default steps are 1, 2, 4, 8, 16, 30 s, capped at 30', () {
    final b = BackoffSchedule(jitter: 0);
    final delays = [for (var i = 0; i < 8; i++) b.nextDelay()];
    expect(delays, [
      _s,
      _s * 2,
      _s * 4,
      _s * 8,
      _s * 16,
      _s * 30,
      _s * 30,
      _s * 30,
    ]);
    expect(b.attempts, 8);
  });

  test('success resets to the first step', () {
    final b = BackoffSchedule(jitter: 0);
    b.nextDelay();
    b.nextDelay();
    b.nextDelay();
    b.reset();
    expect(b.attempts, 0);
    expect(b.nextDelay(), _s);
  });

  test('jitter spreads each step symmetrically by the injected random', () {
    final low = BackoffSchedule(jitter: 0.2, random: FixedRandom(0.0));
    final high = BackoffSchedule(jitter: 0.2, random: FixedRandom(1.0));
    final mid = BackoffSchedule(jitter: 0.2, random: FixedRandom(0.5));
    expect(low.nextDelay(), const Duration(milliseconds: 800));
    expect(high.nextDelay(), const Duration(milliseconds: 1200));
    expect(mid.nextDelay(), _s);
    expect(low.nextDelay(), const Duration(milliseconds: 1600));
  });

  test('Retry-After is honored: never shorter than the server asked', () {
    final b = BackoffSchedule(jitter: 0.2, random: FixedRandom(0.0));
    expect(b.nextDelay(retryAfter: _s * 10), _s * 10);
    // A Retry-After shorter than the step does not shorten the step.
    expect(
      b.nextDelay(retryAfter: const Duration(milliseconds: 1)),
      const Duration(milliseconds: 1600),
    );
  });

  test(
    'offline / capability missing / permanent use their own fixed waits',
    () {
      for (final (reason, wait) in [
        (BackoffReason.offline, BackoffSchedule.offlineWait),
        (BackoffReason.capabilityMissing, BackoffSchedule.capabilityWait),
        (BackoffReason.permanent, BackoffSchedule.permanentWait),
      ]) {
        final b = BackoffSchedule(jitter: 0);
        expect(b.nextDelay(reason: reason), wait);
        expect(b.nextDelay(reason: reason), wait, reason: 'no growth');
        // They do not consume the transient ladder.
        expect(b.attempts, 0);
        expect(b.nextDelay(), _s);
      }
    },
  );

  test('the special waits are long enough not to busy-loop by default', () {
    final b = BackoffSchedule();
    for (final reason in [
      BackoffReason.offline,
      BackoffReason.capabilityMissing,
      BackoffReason.permanent,
    ]) {
      expect(
        b.nextDelay(reason: reason),
        greaterThanOrEqualTo(_s * 30),
        reason: '$reason',
      );
    }
  });

  test('invalid configuration is rejected', () {
    expect(() => BackoffSchedule(jitter: -0.1), throwsArgumentError);
    expect(() => BackoffSchedule(jitter: 1.0), throwsArgumentError);
  });
}
