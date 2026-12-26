import 'package:flutter_test/flutter_test.dart';

import 'fake_clock.dart';
import 'run_async_until.dart';

/// Each turn of a wait takes four of the ten seconds it has.
const _turn = Duration(seconds: 4);

void main() {
  _limitTests();
}

Matcher _failsWith(String message) =>
    throwsA(isA<TestFailure>().having((f) => f.message, 'message', message));

void _limitTests() {
  testWidgets('a thing that is lost and comes back does not start the limit '
      'again', (tester) async {
    final clock = SteppingClock(_turn);

    await expectLater(
      runAsyncUntil(
        tester,
        () => false,
        reason: 'both',
        progress: () => (there: clock.readings.isOdd ? 1 : 0, missing: 1),
        clock: clock,
      ),
      _failsWith('Waited 10 s for: both; 1 missing'),
    );

    // One turn brings the first, two more pass the limit.
    expect(clock.readings, 4);
  });

  testWidgets('a wait that counts nothing has its limit from the start', (
    tester,
  ) async {
    final clock = SteppingClock(_turn);

    await expectLater(
      runAsyncUntil(tester, () => false, reason: 'never', clock: clock),
      _failsWith('Waited 10 s for: never'),
    );

    expect(clock.readings, 3);
  });
}
