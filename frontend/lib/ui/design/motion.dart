import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Whether things may move below it. A part that moves reads it by itself.
class OsmlMotion extends InheritedWidget {
  const OsmlMotion({super.key, required this.allowed, required super.child});

  final bool allowed;

  /// What the nearest [OsmlMotion] says, false without one; [context] rebuilds
  /// when it changes.
  static bool allowedOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<OsmlMotion>()?.allowed ??
      false;

  @override
  bool updateShouldNotify(OsmlMotion oldWidget) => allowed != oldWidget.allowed;
}

/// The time a moving part is drawn at.
///
/// It runs on a ticker while [runs] and motion is allowed. While the ticker
/// mode is off it holds its time, and goes on from there afterwards; the time
/// in between is not counted. Where motion is not allowed, or without [runs],
/// it stands at zero, and it starts from zero again.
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
  final _time = ValueNotifier(Duration.zero);
  late final Ticker _ticker = Ticker(_tick);

  /// The time that had run when the ticker was started.
  Duration _before = Duration.zero;

  void _tick(Duration sinceStart) => _time.value = _before + sinceStart;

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
    final ticks = moves && TickerMode.valuesOf(context).enabled;
    if (!ticks) _ticker.stop();
    if (!moves) _time.value = Duration.zero;
    if (ticks && !_ticker.isActive) {
      _before = _time.value;
      unawaited(_ticker.start());
    }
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
