import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/motion.dart';

import 'motion_stage.dart';

void main() {
  _valueTests();
  _clockTests();
  _pauseTests();
}

void _valueTests() {
  testWidgets('motion is what the nearest value says, and not allowed without '
      'one', (tester) async {
    late bool without;
    late bool nearest;

    await tester.pumpWidget(
      Builder(
        builder: (context) {
          without = OsmlMotion.allowedOf(context);
          return OsmlMotion(
            allowed: false,
            child: OsmlMotion(
              allowed: true,
              child: Builder(
                builder: (context) {
                  nearest = OsmlMotion.allowedOf(context);
                  return const SizedBox();
                },
              ),
            ),
          );
        },
      ),
    );

    expect(without, isFalse);
    expect(nearest, isTrue);
  });

  testWidgets('a reader rebuilds when the value changes and not otherwise', (
    tester,
  ) async {
    final seen = <bool>[];
    final reader = Builder(
      builder: (context) {
        seen.add(OsmlMotion.allowedOf(context));
        return const SizedBox();
      },
    );
    Future<void> pump({required bool allowed}) =>
        tester.pumpWidget(OsmlMotion(allowed: allowed, child: reader));

    await pump(allowed: true);
    await pump(allowed: true);
    expect(seen, [true]);

    await pump(allowed: false);
    expect(seen, [true, false]);
  });
}

/// A clock whose time and number of builds can be read. Something listens to
/// the time while it is [shown].
class _ReadClock {
  final shown = ValueNotifier(true);
  late ValueListenable<Duration> time;
  int builds = 0;

  Widget call({bool runs = true}) => MotionClock(
    runs: runs,
    builder: (context, time) {
      this.time = time;
      builds++;
      return ValueListenableBuilder(
        valueListenable: shown,
        builder: (context, shown, _) => shown
            ? ValueListenableBuilder(
                valueListenable: time,
                builder: (context, _, _) => const SizedBox(),
              )
            : const SizedBox(),
      );
    },
  );
}

void _clockTests() {
  testWidgets('a clock runs with the frames and builds nothing for them', (
    tester,
  ) async {
    final clock = _ReadClock();

    await tester.pumpWidget(MotionStage(child: clock()));
    expect(clock.time.value, Duration.zero);

    await runFor(tester, const Duration(milliseconds: 1300));
    await tester.pump(const Duration(milliseconds: 700));

    expect(clock.time.value, const Duration(seconds: 2));
    expect(clock.builds, 1);
  });

  for (final (what, motion, runs) in [
    ('where motion is not allowed', false, true),
    ('where nobody says whether motion is allowed', null, true),
    ('with nothing to move', true, false),
  ]) {
    testWidgets('a clock $what stands at zero without a frame', (tester) async {
      final clock = _ReadClock();

      await tester.pumpWidget(
        MotionStage(
          motion: motion,
          child: clock(runs: runs),
        ),
      );
      expect(tester.binding.hasScheduledFrame, isFalse);

      await tester.pump(const Duration(seconds: 5));
      expect(clock.time.value, Duration.zero);
    });
  }
}

void _pauseTests() {
  testWidgets('a clock does not count the time its ticker mode is off', (
    tester,
  ) async {
    final clock = _ReadClock();
    final part = clock();
    Future<void> pump({required bool ticking}) =>
        tester.pumpWidget(MotionStage(ticking: ticking, child: part));

    await pump(ticking: false);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(seconds: 7));
    await pump(ticking: true);
    await runFor(tester, const Duration(seconds: 1));
    expect(clock.time.value, const Duration(seconds: 1));

    for (var pause = 1; pause <= 3; pause++) {
      await pump(ticking: false);
      await expectNoMoreFrames(tester);
      await tester.pump(const Duration(seconds: 10));
      expect(clock.time.value, Duration(seconds: pause));

      await pump(ticking: true);
      await runFor(tester, const Duration(seconds: 1));
      expect(clock.time.value, Duration(seconds: pause + 1));
    }
  });

  testWidgets('a clock holds its time without a frame while nothing listens '
      'to it', (tester) async {
    final clock = _ReadClock();
    await tester.pumpWidget(MotionStage(child: clock()));
    await runFor(tester, const Duration(seconds: 1));

    clock.shown.value = false;
    await tester.pump();
    await expectNoMoreFrames(tester);
    await tester.pump(const Duration(seconds: 10));
    expect(clock.time.value, const Duration(seconds: 1));

    clock.shown.value = true;
    await runFor(tester, const Duration(seconds: 1));
    expect(clock.time.value, const Duration(seconds: 2));
  });

  for (final (what, still) in [
    ('motion is not allowed', (motion: false, runs: true)),
    ('there is nothing to move', (motion: true, runs: false)),
  ]) {
    testWidgets('a clock goes back to zero when $what any more, and starts '
        'from there', (tester) async {
      final clock = _ReadClock();
      Future<void> pump(({bool motion, bool runs}) state) => tester.pumpWidget(
        MotionStage(
          motion: state.motion,
          child: clock(runs: state.runs),
        ),
      );
      const moving = (motion: true, runs: true);

      await pump(moving);
      await runFor(tester, const Duration(seconds: 4));
      await pump(still);
      expect(clock.time.value, Duration.zero);
      await expectNoMoreFrames(tester);

      await tester.pump(const Duration(seconds: 5));
      await pump(moving);
      await runFor(tester, const Duration(seconds: 1));
      expect(clock.time.value, const Duration(seconds: 1));
    });
  }
}
