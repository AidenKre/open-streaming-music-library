import 'dart:async';
import 'dart:ui' show FrameTiming;

import 'package:flutter/widgets.dart';

// A frame that is never reported does not hold a run up for good.
const _longestPainting = Duration(seconds: 5);

/// Completes once the engine has painted frame number [frame] or a later one,
/// so that a picture of the screen shows it. `endOfFrame` completes earlier,
/// when the frame is only laid out, and a slow device paints a rich page for
/// longer than a second after that. Without a report it completes after five
/// seconds.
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
  final cap = Timer(_longestPainting, finish);
  try {
    await painted.future;
  } finally {
    cap.cancel();
    binding.removeTimingsCallback(onTimings);
  }
}
