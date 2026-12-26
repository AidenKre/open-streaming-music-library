import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/shell/frame_bar_line.dart';

import '../../helpers/osml_app.dart';
import '../../helpers/pressables.dart';

void main() {
  _roomTests();
}

void _roomTests() {
  testWidgets('in a narrower line the gaps shrink, then an extra is left out '
      'and takes no focus until there is room again', (tester) async {
    final parts = Pressables();
    BarLinePart part(String name, {double gap = 0, double? leastGap}) =>
        BarLinePart(
          parts(name, drawing: const Size(100, 40)),
          gap: gap,
          leastGap: leastGap,
        );
    Future<void> showIn(double width) async {
      await tester.pumpWidget(
        osmlApp(
          .dark,
          Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              height: 48,
              child: FrameBarLine(
                start: [part('mark'), part('link', gap: 20, leastGap: 10)],
                end: [part('bell')],
                extras: [part('extra', gap: 20, leastGap: 10)],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    Future<bool> reachesExtra() async {
      parts.reports.clear();
      FocusManager.instance.primaryFocus?.unfocus();
      for (var i = 0; i < 4; i++) {
        await pressKey(tester, LogicalKeyboardKey.tab);
        await pressKey(tester, LogicalKeyboardKey.enter);
      }
      return parts.reports.contains('extra: tap');
    }

    await showIn(600);
    expect(targetOf(tester, 'link').left, 120);
    expect(targetOf(tester, 'bell').left, 380);
    expect(targetOf(tester, 'extra').right, 600);
    expect(await reachesExtra(), isTrue);

    await showIn(438);
    expect(targetOf(tester, 'link').left, 115);
    expect(targetOf(tester, 'extra').right, 438);

    await showIn(427);
    expect(named('extra').hitTestable(), findsNothing);
    expect(targetOf(tester, 'link').left, 120);
    expect(targetOf(tester, 'bell').right, 427);
    expect(await reachesExtra(), isFalse);

    await showIn(428);
    expect(named('extra').hitTestable(), findsOneWidget);
    expect(await reachesExtra(), isTrue);
  });
}
