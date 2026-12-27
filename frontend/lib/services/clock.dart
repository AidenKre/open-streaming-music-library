import 'package:frontend/models/device_time_text.dart';
import 'package:riverpod/riverpod.dart';

/// Elapsed time from a monotonic source (never jumps with wall-clock
/// changes).
abstract interface class MonotonicStopwatch {
  Duration get elapsed;
}

/// The one clock. Playback (cursor-save throttle, listen
/// accounting, click acceptance times), snapshot capture and
/// `capturedNow` read it, so controlled-clock tests override one
/// provider.
abstract interface class Clock {
  /// Wall-clock now, Unix milliseconds UTC.
  int nowUtcMs();

  /// A started monotonic stopwatch.
  MonotonicStopwatch stopwatch();
}

class SystemClock implements Clock {
  const SystemClock();

  @override
  int nowUtcMs() => DateTime.now().toUtc().millisecondsSinceEpoch;

  @override
  MonotonicStopwatch stopwatch() => _SystemStopwatch(Stopwatch()..start());
}

class _SystemStopwatch implements MonotonicStopwatch {
  _SystemStopwatch(this._stopwatch);
  final Stopwatch _stopwatch;

  @override
  Duration get elapsed => _stopwatch.elapsed;
}

final clockProvider = Provider<Clock>((ref) => const SystemClock());

/// The zone the listener is in: that of the device, asked at each instant.
final zoneOffsetProvider = Provider<ZoneOffsetAt>((ref) => deviceZoneOffset);
