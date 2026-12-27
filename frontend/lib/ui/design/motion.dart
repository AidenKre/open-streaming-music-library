import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Whether things may move below it. A part that moves reads it by itself. A
/// route that captures the themes of the place it is opened from takes this
/// along.
class OsmlMotion extends InheritedTheme {
  const OsmlMotion({super.key, required this.allowed, required super.child});

  final bool allowed;

  /// What the nearest [OsmlMotion] says, false without one; [context] rebuilds
  /// when it changes.
  static bool allowedOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<OsmlMotion>()?.allowed ??
      false;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      OsmlMotion(allowed: allowed, child: child);

  @override
  bool updateShouldNotify(OsmlMotion oldWidget) => allowed != oldWidget.allowed;
}

/// The time a moving part is drawn at.
///
/// It runs on a ticker while [runs] and motion is allowed. While the ticker
/// mode is off, or nothing listens to the time, it holds it, and goes on from
/// there afterwards; the time in between is not counted. Where motion is not
/// allowed, or without [runs], it stands at zero, and it starts from zero
/// again.
class MotionClock extends StatefulWidget {
  const MotionClock({super.key, this.runs = true, required this.builder});

  /// Whether there is anything to move.
  final bool runs;

  /// Gets the time that has run, the same object each time. It is not called
  /// again when only the time changes.
  final Widget Function(BuildContext context, ValueListenable<Duration> time)
  builder;

  @override
  State<MotionClock> createState() => _MotionClockState();
}

class _MotionClockState extends State<MotionClock> {
  late final _time = _ClockTime(onListen: _start);
  late final Ticker _ticker = Ticker(_tick);

  /// The time that had run when the ticker was started.
  Duration _before = Duration.zero;

  /// Whether the ticker runs as soon as something listens.
  bool _mayTick = false;

  void _tick(Duration sinceStart) {
    // Not as soon as the last one is gone: a painter that takes the place of
    // another leaves none for a moment.
    if (!_time.isListenedTo) return _ticker.stop();
    _time.value = _before + sinceStart;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _update();
  }

  @override
  void didUpdateWidget(MotionClock oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  void _update() {
    final moves = widget.runs && OsmlMotion.allowedOf(context);
    // A muted ticker counts the time it is muted for, a stopped one does not.
    _mayTick = moves && TickerMode.valuesOf(context).enabled;
    if (!_mayTick) _ticker.stop();
    if (!moves) _time.value = Duration.zero;
    _start();
  }

  void _start() {
    if (!_mayTick || !_time.isListenedTo || _ticker.isActive) return;
    _before = _time.value;
    unawaited(_ticker.start());
  }

  @override
  void dispose() {
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _time);
}

/// The time of a clock, which has to know whether anything listens to it.
class _ClockTime extends ValueNotifier<Duration> {
  _ClockTime({required this.onListen}) : super(Duration.zero);

  final VoidCallback onListen;

  bool get isListenedTo => hasListeners;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    onListen();
  }
}
