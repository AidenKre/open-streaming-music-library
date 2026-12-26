import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/clock.dart';

/// How long [runAsyncUntil] and [turnsUntil] wait, by default, before they
/// fail.
const turnsUntilLimit = Duration(seconds: 10);

/// Turns after which each further turn also waits a real millisecond, so that
/// work on other threads gets time without a core spinning; a condition that
/// holds sooner costs no more than plain turns.
const _quickTurns = 300;

/// Real event-loop turns, each followed by a frame, until [condition] holds:
/// a wait on a condition, not on a count of turns. Drift on an in-memory
/// database needs real turns, which `testWidgets`' fake time does not give.
/// [condition] runs in real async, so it may read the database; a finder in
/// it sees the last frame. Fails with [reason] if the condition does not hold
/// within [limit] of [clock]'s time, for the reason [turnsUntil] gives.
///
/// With [progress], which tells after a frame how many of the things waited for
/// are there and how many are missing, [limit] starts over whenever more are
/// there than ever before, and the failure says how many are missing.
Future<void> runAsyncUntil(
  WidgetTester tester,
  FutureOr<bool> Function() condition, {
  required String reason,
  Duration limit = turnsUntilLimit,
  ({int there, int missing}) Function()? progress,
  Clock clock = const SystemClock(),
}) async {
  var watch = clock.stopwatch();
  var most = 0;
  for (var turn = 0; watch.elapsed < limit; turn++) {
    final done = await tester.runAsync(() async {
      await pumpEventQueue(times: 1);
      if (turn >= _quickTurns) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      return condition();
    });
    await tester.pump();
    if (done == true) return;
    final there = progress?.call().there ?? 0;
    if (there > most) {
      most = there;
      watch = clock.stopwatch();
    }
  }
  final missing = progress == null ? '' : '; ${progress().missing} missing';
  fail('Waited ${limit.inSeconds} s for: $reason$missing');
}

/// Matches the failure of a wait, or of a test, that says [message].
Matcher failsWith(String message) =>
    throwsA(isA<TestFailure>().having((f) => f.message, 'message', message));

/// For a plain test (inside `testWidgets` real delays do not run): event-loop
/// turns until [done] holds; fails with [reason] if it does not within
/// [limit] of wall-clock time, instead of hanging until the test's timeout.
/// The wait ends by the clock, not by a count of turns, because what it
/// waits for may take real time on another thread and, under load, any
/// count of turns can pass first. [maxTurns] is ignored.
Future<void> turnsUntil(
  bool Function() done, {
  required String reason,
  int maxTurns = 1000,
  Duration limit = turnsUntilLimit,
}) async {
  final watch = Stopwatch()..start();
  for (var turn = 0; !done() && watch.elapsed < limit; turn++) {
    await pumpEventQueue(times: 1);
    if (turn >= _quickTurns) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }
  final seconds = (watch.elapsedMilliseconds / 1000).toStringAsFixed(1);
  expect(done(), isTrue, reason: 'Waited $seconds s for: $reason');
}

/// For something that takes real time (a file read on another thread),
/// where a count of turns depends on the machine's load: [future]'s result,
/// waited for until it completes; [limit] of wall-clock time is only the
/// failure bound, after which it fails with [reason].
Future<T> withinTime<T>(
  Future<T> future, {
  required String reason,
  Duration limit = const Duration(seconds: 10),
}) => future.timeout(
  limit,
  onTimeout: () => fail('Waited ${limit.inSeconds} s for: $reason'),
);

/// A wait on the thing's own signal: the first value [subscribe] delivers
/// that [matches] holds for. [subscribe] takes a value callback and returns
/// its unsubscribe callback; an adapter registers its listener before it
/// reads the current state, and may hand that state over inline, before the
/// unsubscribe callback exists. The wait listens before [trigger] runs, so a
/// value published inside the trigger is seen. It completes once and stops
/// listening on a match, on an error of [matches] or [trigger] (rethrown
/// with its own stack), or when the test ends. No limit of its own: a value
/// that never comes fails at the test runner's timeout.
Future<T> waitForEmission<T>({
  required void Function() Function(void Function(T value) onValue) subscribe,
  required bool Function(T value) matches,
  FutureOr<void> Function()? trigger,
}) async {
  final result = Completer<T>();
  void Function()? unsubscribe;
  var closed = false;
  void close() {
    final stop = unsubscribe;
    if (closed || stop == null) return;
    closed = true;
    stop();
  }

  void onValue(T value) {
    if (result.isCompleted) return;
    try {
      if (!matches(value)) return;
      result.complete(value);
    } catch (error, stack) {
      result.completeError(error, stack);
    }
    close();
  }

  unsubscribe = subscribe(onValue);
  if (result.isCompleted) close();
  addTearDown(close);
  if (trigger != null) {
    try {
      await trigger();
    } catch (_) {
      close();
      result.future.ignore();
      rethrow;
    }
  }
  return result.future;
}

/// [future]'s result, waited for through [turnsUntil] (so the wait ends by
/// its clock limit, not by [maxTurns]); fails with [reason] if it has not
/// completed by then. An error it completes with is rethrown.
Future<T> withinTurns<T>(
  Future<T> future, {
  required String reason,
  int maxTurns = 1000,
}) async {
  var done = false;
  T? value;
  Object? error;
  StackTrace? stack;
  unawaited(
    future.then(
      (v) {
        value = v;
        done = true;
      },
      onError: (Object e, StackTrace s) {
        error = e;
        stack = s;
        done = true;
      },
    ),
  );
  await turnsUntil(() => done, reason: reason, maxTurns: maxTurns);
  if (error != null) Error.throwWithStackTrace(error!, stack!);
  return value as T;
}
