import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../helpers/fake_clock.dart';
import 'cover_stage.dart';

/// Each turn of a wait takes four of the ten seconds it has.
const _turn = Duration(seconds: 4);

void main() {
  _arrivingTests();
  _missingTests();
}

/// Four covers that load, and one of an item without a picture.
Future<CoverStage> _covers(WidgetTester tester) async {
  final stage = CoverStage(tester);
  await stage.show(const [Cover(1), Cover(2), Cover(3), Cover(4), Cover(null)]);
  return stage;
}

void _arrivingTests() {
  testWidgets('covers that arrive one after the other are waited for longer '
      'than the limit', (tester) async {
    final stage = await _covers(tester);
    final picture = stripes();
    // One every eight seconds.
    final clock = SteppingClock(
      _turn,
      onReading: (reading) {
        if (reading.isEven) stage.covers.arrive(reading ~/ 2, picture);
      },
    );

    await untilEveryPicture(tester, clock: clock);

    // The last arrives before turn 8, and turn 9 finds it on the screen.
    expect(clock.readings, 9);
    expect(pictureIn(tester, coverOf(4)), isNotNull);
  });
}

void _missingTests() {
  testWidgets('a cover that never gets its picture fails the wait, the limit '
      'after the last one that did, and it says how many are missing', (
    tester,
  ) async {
    final stage = await _covers(tester);
    final picture = stripes();
    final clock = SteppingClock(
      _turn,
      onReading: (reading) {
        if (reading == 2) stage.covers.arrive(1, picture);
      },
    );

    await expectLater(
      untilEveryPicture(tester, clock: clock),
      throwsA(
        isA<TestFailure>().having(
          (failure) => failure.message,
          'message',
          'Waited 10 s for: every cover to have its picture; 3 missing',
        ),
      ),
    );

    // Two readings up to the arrival, three until ten seconds have passed.
    expect(clock.readings, 5);
  });
}
