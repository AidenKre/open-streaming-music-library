import 'dart:async';

/// Arms a timer: `Timer.new` in the app.
typedef StartTimer = Timer Function(Duration, void Function());

/// Waits for [work] for at most [bound]. An error from [work] in that time is
/// passed on; after it, [work] goes on unwatched.
Future<void> waitAtMost(
  Future<void> work,
  Duration bound,
  StartTimer startTimer,
) {
  final done = Completer<void>();
  final timer = startTimer(bound, () {
    if (!done.isCompleted) done.complete();
  });
  unawaited(
    work.then<void>(
      (_) {
        if (!done.isCompleted) done.complete();
      },
      onError: (Object error, StackTrace stack) {
        if (!done.isCompleted) done.completeError(error, stack);
      },
    ),
  );
  return done.future.whenComplete(timer.cancel);
}
