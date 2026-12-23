import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Whether things may move below it. A part that moves reads it by itself.
class OsmlMotion extends InheritedWidget {
  const OsmlMotion({super.key, required this.allowed, required super.child});

  final bool allowed;

  /// What the nearest [OsmlMotion] says, false without one; [context] rebuilds
  /// when it changes.
  static bool allowedOf(BuildContext context) => throw UnimplementedError();

  @override
  bool updateShouldNotify(OsmlMotion oldWidget) => throw UnimplementedError();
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
  @override
  Widget build(BuildContext context) => throw UnimplementedError();
}
