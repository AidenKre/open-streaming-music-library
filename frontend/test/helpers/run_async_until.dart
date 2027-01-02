import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/services/clock.dart';

/// How long a wait of this file lasts before it fails, unless it is told
/// another limit.
const waitLimit = Duration(seconds: 10);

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
  Duration limit = waitLimit,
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
Matcher failsWith(Object message) =>
    throwsA(isA<TestFailure>().having((f) => f.message, 'message', message));

/// For a plain test (inside `testWidgets` real delays do not run): event-loop
/// turns until [done] holds; fails with [reason] if it does not within
/// [limit] of wall-clock time, instead of hanging until the test's timeout.
/// The wait ends by the clock, not by a count of turns, because what it
/// waits for may take real time on another thread and, under load, any
/// count of turns can pass first.
Future<void> turnsUntil(
  bool Function() done, {
  required String reason,
  Duration limit = waitLimit,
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
  Duration limit = waitLimit,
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
/// with its own stack), on the error of [failure], after [waitLimit], or when
/// the test ends.
///
/// A value that has not come within [waitLimit] fails the wait, naming
/// [waitedFor] (without it, the type) and the last value delivered, as
/// [describe] writes it.
Future<T> waitForEmission<T>({
  required void Function() Function(void Function(T value) onValue) subscribe,
  required bool Function(T value) matches,
  FutureOr<void> Function()? trigger,
  Future<Never>? failure,
  String? waitedFor,
  String Function(T? last)? describe,
}) async {
  // An error that comes while [trigger] runs is still the wait's to throw.
  final result = Completer<T>()..future.ignore();
  void Function()? unsubscribe;
  Timer? timer;
  var closed = false;
  void close() {
    timer?.cancel();
    final stop = unsubscribe;
    if (closed || stop == null) return;
    closed = true;
    stop();
  }

  var hasShown = false;
  T? last;
  void onValue(T value) {
    if (result.isCompleted) return;
    hasShown = true;
    last = value;
    try {
      if (!matches(value)) return;
      result.complete(value);
    } catch (error, stack) {
      result.completeError(error, stack);
    }
    close();
  }

  void giveUp() {
    final shown =
        describe?.call(last) ?? (hasShown ? _written(last) : 'nothing');
    result.completeError(
      TestFailure(
        'Waited ${waitLimit.inSeconds} s for ${waitedFor ?? 'a matching $T'}. '
        'It stayed at $shown',
      ),
      StackTrace.current,
    );
    close();
  }

  unsubscribe = subscribe(onValue);
  if (result.isCompleted) {
    close();
  } else {
    timer = Timer(waitLimit, giveUp);
  }
  addTearDown(close);
  _failOn(failure, result, close);
  if (trigger != null) {
    try {
      await trigger();
    } catch (_) {
      close();
      rethrow;
    }
  }
  return result.future;
}

/// Ends the wait for [result] with the error of [failure], if that comes first.
void _failOn<T>(
  Future<Never>? failure,
  Completer<T> result,
  void Function() close,
) => unawaited(
  failure?.then<void>(
    (_) {},
    onError: (Object error, StackTrace stack) {
      if (result.isCompleted) return;
      result.completeError(error, stack);
      close();
    },
  ),
);

/// [value] with the fields of each value class in it, which its own text
/// leaves out.
String _written(Object? value) => switch (value) {
  // Reason: only the fields tell one state from another in a failure.
  // ignore: invalid_use_of_protected_member
  ValueEqual() => '${value.runtimeType}${_written(value.fields)}',
  Iterable() => '[${value.map(_written).join(', ')}]',
  Map() => '{${value.entries.map(_writtenEntry).join(', ')}}',
  _ => '$value',
};

String _writtenEntry(MapEntry<Object?, Object?> entry) =>
    '${_written(entry.key)}: ${_written(entry.value)}';
