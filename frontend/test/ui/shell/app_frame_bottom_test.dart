import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import 'app_frame_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _pageBarTests();
  _heightTests();
}

void _pageBarTests() {
  testWidgets('the bar of a page stands in the place of the mini player until '
      'the page goes, and the tabs stay', (tester) async {
    setWindow(tester, const Size(390, 844));
    final stage = FrameStage(tester, banners: [40]);
    await stage.show();
    void expectMiniPlayer() {
      expect(named('select bar'), findsNothing);
      expect(
        stage.placeOf('mini player'),
        const Rect.fromLTRB(0, 732, 390, 788),
      );
      expect(stage.placeOf('banner 0').bottom, 732);
    }

    expectMiniPlayer();

    stage.selectBar.value = 126;
    await tester.pumpAndSettle();
    expect(named('mini player').hitTestable(), findsNothing);
    expect(stage.placeOf('select bar'), const Rect.fromLTRB(0, 662, 390, 788));
    expect(stage.placeOf('banner 0').bottom, 662);
    expect(await stage.press('add'), ['add']);
    expect(await stage.pressTab(.search), ['tab search']);

    stage.isPageOpen.value = false;
    await tester.pumpAndSettle();
    expectMiniPlayer();
    expect(await stage.press('pause'), ['pause']);
  });
}

void _heightTests() {
  testWidgets('over many steps the frame tells the height at its bottom after '
      'each change, and its panel area that without the banners', (
    tester,
  ) async {
    final random = Random(5);
    T oneOf<T>(List<T> values) => values[random.nextInt(values.length)];

    final stage = FrameStage(tester, banners: [0, 0, 0]);
    var window = const Size(390, 844);
    var safeArea = 0.0;
    var keyboard = 0.0;
    setWindow(tester, window);
    await stage.show();
    expect(stage.bottomHeights.last, 112);

    for (var step = 0; step < 150; step++) {
      switch (random.nextInt(7)) {
        case 0 || 1:
          oneOf(stage.banners).value = oneOf([0, 24, 60, 110]);
        case 2:
          stage.miniPlayer.value = oneOf([0, 56, 72]);
        case 3:
          stage.selectBar.value = oneOf([null, 48, 126]);
        case 4:
          keyboard = oneOf([0, 0, 300]);
        case 5:
          safeArea = oneOf([0, 34]);
        default:
          window = Size(390, oneOf([600, 844]));
      }
      setWindow(
        tester,
        window,
        safeArea: EdgeInsets.only(bottom: safeArea),
        keyboard: keyboard,
      );
      await tester.pumpAndSettle();

      final reason = 'step $step';
      final isTyping = keyboard > 0;
      final tabs = isTyping ? 0.0 : 56 + safeArea;
      final bar = isTyping
          ? 0.0
          : tabs + (stage.selectBar.value ?? stage.miniPlayer.value);
      final wanted = stage.banners.fold(0.0, (sum, each) => sum + each.value);
      final banners = isTyping ? 0.0 : min(wanted, window.height * 0.3);
      expect(
        stage.bottomHeights.last,
        closeTo(bar + banners, 0.01),
        reason: reason,
      );
      expect(
        stage.placeOf('page').bottom,
        closeTo(window.height - keyboard - bar - banners, 0.01),
        reason: reason,
      );
      final clear = stage.area.clearHeights.value;
      expect(clear.bar, closeTo(bar, 0.01), reason: reason);
      expect(clear.tabs, closeTo(tabs, 0.01), reason: reason);
    }

    final told = stage.bottomHeights;
    for (var i = 1; i < told.length; i++) {
      expect(told[i], isNot(told[i - 1]), reason: 'told twice');
    }
  });
}
