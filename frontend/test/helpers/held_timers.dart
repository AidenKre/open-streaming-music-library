import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'fake_clock.dart';

/// The timers of [shortest] or longer, which fire as [clock] is moved with
/// [elapse] and take no real time. Every shorter one is left as it is.
///
/// For code that starts its timers itself and goes by the clock, such as one
/// that looks again every minute. Code that is handed its timers takes the
/// `ManualTimers` of `upload_manager_harness.dart`, which a test fires by hand.
class HeldTimers {
  HeldTimers(this.clock, {this.shortest = const Duration(minutes: 1)});

  final FakeClock clock;
  final Duration shortest;
  final _timers = <_HeldTimer>[];

  /// The [body] of a test whose long timers are held.
  Future<void> Function() during(Future<void> Function() body) =>
      () => runZoned(
        body,
        zoneSpecification: ZoneSpecification(
          createTimer: (_, parent, zone, wait, callback) => _isLong(wait)
              ? _hold(wait, (_) => zone.runGuarded(callback))
              : parent.createTimer(zone, wait, callback),
          createPeriodicTimer: (_, parent, zone, wait, callback) =>
              _isLong(wait)
              ? _hold(
                  wait,
                  (timer) => zone.runGuarded(() => callback(timer)),
                  isPeriodic: true,
                )
              : parent.createPeriodicTimer(zone, wait, callback),
        ),
      );

  bool _isLong(Duration wait) => wait >= shortest;

  Timer _hold(
    Duration wait,
    void Function(Timer timer) fire, {
    bool isPeriodic = false,
  }) {
    final timer = _HeldTimer(
      wait,
      fire,
      due: clock.nowUtcMs() + wait.inMilliseconds,
      isPeriodic: isPeriodic,
    );
    _timers.add(timer);
    return timer;
  }

  /// Moves the clock on by [time] and fires what is due by then, in turn, each
  /// at its own time.
  Future<void> elapse(Duration time) async {
    final end = clock.nowUtcMs() + time.inMilliseconds;
    for (var timer = _nextBy(end); timer != null; timer = _nextBy(end)) {
      _moveTo(timer.due);
      timer.run();
      await pumpEventQueue(times: 1);
    }
    _moveTo(end);
  }

  _HeldTimer? _nextBy(int end) {
    final due = [
      for (final timer in _timers)
        if (timer.isActive && timer.due <= end) timer,
    ]..sort((a, b) => a.due.compareTo(b.due));
    return due.firstOrNull;
  }

  void _moveTo(int utcMs) =>
      clock.advance(Duration(milliseconds: utcMs - clock.nowUtcMs()));
}

class _HeldTimer implements Timer {
  _HeldTimer(
    this._wait,
    this._fire, {
    required this.due,
    required bool isPeriodic,
  }) : _isPeriodic = isPeriodic;

  final Duration _wait;
  final void Function(Timer timer) _fire;
  final bool _isPeriodic;

  /// When it fires next, in UTC milliseconds.
  int due;

  @override
  bool isActive = true;

  @override
  int tick = 0;

  void run() {
    tick++;
    due += _wait.inMilliseconds;
    if (!_isPeriodic) isActive = false;
    _fire(this);
  }

  @override
  void cancel() => isActive = false;
}
