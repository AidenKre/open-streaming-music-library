import 'dart:async';
import 'dart:ui' show FrameTiming;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/scenarios/painted_frame.dart';

/// Tells the app that the engine has painted frame number [frame].
void _paint(WidgetTester tester, int frame) =>
    tester.binding.platformDispatcher.onReportTimings!([
      FrameTiming(
        vsyncStart: 0,
        buildStart: 0,
        buildFinish: 0,
        rasterStart: 0,
        rasterFinish: 0,
        rasterFinishWallTime: 0,
        frameNumber: frame,
      ),
    ]);

void main() {
  testWidgets('a frame counts as painted once the engine reports it or a later '
      'one, not when it reports one before', (tester) async {
    for (final reported in [7, 8]) {
      var isPainted = false;
      unawaited(framePainted(7).then((_) => isPainted = true));

      _paint(tester, 6);
      await tester.pump();
      expect(isPainted, isFalse);

      _paint(tester, reported);
      await tester.pump();
      expect(isPainted, isTrue);
    }
  });

  testWidgets('a frame that is never reported is waited for five seconds, and '
      'none where the engine draws nothing', (tester) async {
    var isOver = false;
    unawaited(framePainted(7).then((_) => isOver = true));
    await tester.pump(const Duration(milliseconds: 4999));
    expect(isOver, isFalse);
    await tester.pump(const Duration(milliseconds: 1));
    expect(isOver, isTrue);

    isOver = false;
    unawaited(framePainted(-1).then((_) => isOver = true));
    await tester.pump();
    expect(isOver, isTrue);
  });
}
