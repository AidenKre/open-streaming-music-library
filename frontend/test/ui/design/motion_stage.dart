import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/painted_pixels.dart';

/// Where the part on a [MotionStage] stands. What is printed beside its box is
/// still on the screen.
const stageCorner = Offset(40, 40);

/// One part on the bare dark background, in at most [room], under a motion
/// value and a ticker mode.
class MotionStage extends StatelessWidget {
  const MotionStage({
    super.key,
    this.motion = true,
    this.ticking = true,
    this.room = const BoxConstraints(maxWidth: 120),
    required this.child,
  });

  /// Null for no [OsmlMotion] above [child].
  final bool? motion;

  final bool ticking;
  final BoxConstraints room;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const osml = OsmlTokens.dark;
    final motion = this.motion;

    return Directionality(
      textDirection: TextDirection.ltr,
      child: OsmlTheme(
        tokens: osml,
        child: DefaultTextStyle(
          style: TextStyle(color: osml.color(.text)),
          child: TickerMode(
            enabled: ticking,
            child: RepaintBoundary(
              child: ColoredBox(
                color: osml.color(.background),
                child: Stack(
                  children: [
                    Positioned(
                      left: stageCorner.dx,
                      top: stageCorner.dy,
                      child: ConstrainedBox(
                        constraints: room,
                        child: motion == null
                            ? child
                            : OsmlMotion(allowed: motion, child: child),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Makes the screen a little larger than any part on it, until the end of the
/// test.
void useStageScreen(WidgetTester tester) {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = const Size(400, 200) * 2;
  addTearDown(tester.view.reset);
}

/// Lets a clock that has just been started or allowed to go on do so, then
/// runs it for [time].
Future<void> runFor(WidgetTester tester, Duration time) async {
  await tester.pump();
  await tester.pump(time);
}

/// Checks that nothing asks for another frame once the one that a running
/// ticker had already asked for is drawn.
Future<void> expectNoMoreFrames(WidgetTester tester) async {
  await tester.pump();
  expect(tester.binding.hasScheduledFrame, isFalse);
}

/// The pixels of the [MotionStage] on the screen.
Future<PaintedPixels> stagePixels(WidgetTester tester) =>
    PaintedPixels.of(tester, find.byType(MotionStage));

/// Where [area] of the part stands on the screen.
Rect onStage(Rect area) => area.shift(stageCorner);

/// Whether [color] is printed on, not bare background.
bool isInk(Color color) =>
    colourDistance(color, OsmlTokens.dark.color(.background)) > 0.02;
