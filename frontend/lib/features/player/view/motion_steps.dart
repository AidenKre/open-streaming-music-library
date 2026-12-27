import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/state_after_build.dart';

/// Builds what moves in steps, once for each [step] of time.
class MotionSteps extends StatelessWidget {
  const MotionSteps({super.key, required this.step, required this.builder});

  final Duration step;

  /// Gets the time of the last step, null where nothing may move.
  final Widget Function(BuildContext context, Duration? time) builder;

  @override
  Widget build(BuildContext context) => MotionClock(
    builder: (context, time) => _Steps(
      time: time,
      step: step,
      builder: (context, time) =>
          builder(context, OsmlMotion.allowedOf(context) ? time : null),
    ),
  );
}

class _Steps extends StatefulWidget {
  const _Steps({required this.time, required this.step, required this.builder});

  final ValueListenable<Duration> time;
  final Duration step;
  final Widget Function(BuildContext context, Duration time) builder;

  @override
  State<_Steps> createState() => _StepsState();
}

class _StepsState extends State<_Steps> with StateAfterBuild {
  late Duration _shown;

  Duration get _lastStep =>
      widget.step *
      (widget.time.value.inMicroseconds ~/ widget.step.inMicroseconds);

  @override
  Listenable get followed => widget.time;

  @override
  void takeFollowed() => _shown = _lastStep;

  @override
  void followedChanged() {
    if (_lastStep != _shown) super.followedChanged();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _shown);
}
