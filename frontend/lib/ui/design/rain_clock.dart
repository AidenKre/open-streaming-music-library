import 'dart:async';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// How long the rain falls before it begins again, on its own clock, which goes
/// at half speed.
const rainLoop = Duration(seconds: 10);

/// The seconds since the loop began, on the clock of the rain, after it has
/// fallen for [time].
double rainSecondsAt(Duration time) =>
    time.inMicroseconds /
    2 %
    rainLoop.inMicroseconds /
    Duration.microsecondsPerSecond;

/// Counts how long the rain of a widget has fallen, ten times a second. It
/// stands still while there is no rain, where [TickerMode] is off and while the
/// app is in the background, and goes on from there.
///
/// It is no `MotionClock`, which has every frame of the screen drawn and begins
/// at zero again once motion is allowed again.
mixin RainClock<W extends StatefulWidget> on State<W> {
  static const _step = Duration(milliseconds: 100);

  final rainTime = ValueNotifier(Duration.zero);

  late final AppLifecycleListener _lifecycle;
  Timer? _timer;

  bool get isFalling;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: (_) => _runOrRest());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _runOrRest();
  }

  @override
  void didUpdateWidget(W oldWidget) {
    super.didUpdateWidget(oldWidget);
    _runOrRest();
  }

  void _runOrRest() {
    final isSeen =
        TickerMode.valuesOf(context).enabled &&
        SchedulerBinding.instance.framesEnabled;
    if (isFalling && isSeen) {
      _timer ??= Timer.periodic(_step, (_) => rainTime.value += _step);
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle.dispose();
    rainTime.dispose();
    super.dispose();
  }
}
