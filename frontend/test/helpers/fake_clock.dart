import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/clock.dart';

/// A controllable clock: [advance] moves both wall and monotonic time.
class FakeClock implements Clock {
  FakeClock({int startUtcMs = 1800000000000}) : _wallMs = startUtcMs;
  int _wallMs;
  Duration _monotonic = Duration.zero;

  void advance(Duration by) {
    _wallMs += by.inMilliseconds;
    _monotonic += by;
  }

  /// Moves only wall time (a clock correction); stopwatches are unaffected.
  void jumpWallClock(Duration by) => _wallMs += by.inMilliseconds;

  @override
  int nowUtcMs() => _wallMs;

  @override
  MonotonicStopwatch stopwatch() => _FakeStopwatch(this, _monotonic);
}

class _FakeStopwatch implements MonotonicStopwatch {
  _FakeStopwatch(this._clock, this._start);
  final FakeClock _clock;
  final Duration _start;

  @override
  Duration get elapsed => _clock._monotonic - _start;
}

/// A clock that moves on by [step] each time a stopwatch of it is read, and
/// tells [onReading] how many readings there have been. The hundredth and one
/// fails the test: a wait that reads it does not give up.
class SteppingClock extends FakeClock {
  SteppingClock({this.onReading});

  static const step = Duration(seconds: 4);
  final void Function(int reading)? onReading;
  int readings = 0;

  @override
  MonotonicStopwatch stopwatch() => _SteppingStopwatch(this, super.stopwatch());
}

class _SteppingStopwatch implements MonotonicStopwatch {
  _SteppingStopwatch(this._clock, this._elapsed);
  final SteppingClock _clock;
  final MonotonicStopwatch _elapsed;

  @override
  Duration get elapsed {
    if (++_clock.readings > 100) fail('the wait does not give up');
    _clock
      ..advance(SteppingClock.step)
      ..onReading?.call(_clock.readings);
    return _elapsed.elapsed;
  }
}
