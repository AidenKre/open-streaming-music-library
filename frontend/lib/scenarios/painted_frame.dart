import 'dart:async';
import 'dart:ui' show FrameTiming;

import 'package:flutter/widgets.dart';

/// Completes once the engine has painted frame number [frame] or a later one,
/// so that a picture of the screen shows it. `endOfFrame` completes earlier,
/// when the frame is only laid out, and a slow device paints a rich page for
/// longer than a second after that. Without a report it waits until
/// [calledOff] completes.
Future<void> framePainted(int frame, {Future<void>? calledOff}) async {
  final binding = WidgetsBinding.instance;
  final painted = Completer<void>();
  void finish() {
    if (!painted.isCompleted) painted.complete();
  }

  void onTimings(List<FrameTiming> timings) {
    if (timings.any((timing) => timing.frameNumber >= frame)) finish();
  }

  binding.addTimingsCallback(onTimings);
  try {
    await Future.any([painted.future, ?calledOff]);
  } finally {
    binding.removeTimingsCallback(onTimings);
  }
}
