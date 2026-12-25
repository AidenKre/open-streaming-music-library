import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/shell/shell_banner_region.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'app_frame_stage.dart';

const _phone = Size(390, 844);
const _short = Size(390, 320);

void main() {
  setUpAll(loadAppFonts);

  _keyboardTests();
  _bannerTests();
  _shortWindowTests();
  _safeAreaTests();
}

void _keyboardTests() {
  testWidgets('the keyboard hides the bars at the bottom, and in a short '
      'window the top bar too, while the page keeps what is typed', (
    tester,
  ) async {
    setWindow(tester, _phone);
    final stage = FrameStage(tester, banners: [40])..showsTopBar = true;
    await stage.show();
    stage.focus.requestFocus();
    await tester.pump();
    await tester.enterText(find.byType(EditableText), 'mira');

    void expectTyping({required bool hasTopBar, required double pageBottom}) {
      for (final name in ['banner 0', 'mini player']) {
        expect(stage.canPress(name), isFalse, reason: name);
      }
      expect(find.text('Home').hitTestable(), findsNothing);
      expect(stage.canPress('settings'), hasTopBar);
      expect(stage.placeOf('page').bottom, pageBottom);
      expect(stage.bottomHeights.last, 0);
      expect(stage.typed.text, 'mira');
      expect(stage.focus.hasFocus, isTrue);
    }

    setWindow(tester, _phone, keyboard: 336);
    await tester.pumpAndSettle();
    expectTyping(hasTopBar: true, pageBottom: 508);

    setWindow(tester, _short, keyboard: 230);
    await tester.pumpAndSettle();
    expectTyping(hasTopBar: false, pageBottom: 90);
    expect(stage.placeOf('page').top, 0);

    setWindow(tester, _short);
    await tester.pumpAndSettle();
    for (final name in ['bell', 'dismiss 0', 'pause']) {
      expect(stage.canPress(name), isTrue, reason: name);
    }
    expect(find.text('Home').hitTestable(), findsOneWidget);
    expect(stage.bottomHeights.last, 152);
    expect(stage.pagesMade, 1);
  });

  for (final top in [0.0, 47.0]) {
    testWidgets('above the keyboard the page has room for a line of input, and '
        'the top bar wherever there is enough for both, with a safe area of '
        '$top at the top', (tester) async {
      final stage = FrameStage(tester)..showsTopBar = true;

      final least = 90 + top;
      for (var left = least; left <= 300; left += 10) {
        setWindow(
          tester,
          _phone,
          safeArea: EdgeInsets.only(top: top),
          keyboard: _phone.height - left,
        );
        await stage.show();

        expect(
          stage.placeOf('page').height,
          greaterThanOrEqualTo(48),
          reason: '$left above the keyboard',
        );
        if (left == least) {
          expect(stage.canPress('settings'), isFalse);
          expect(
            stage.placeOf('page').top,
            top,
            reason: 'the page keeps clear of the safe area itself',
          );
        }
        if (left >= 180 + top) expect(stage.canPress('settings'), isTrue);
      }
    });
  }
}

void _bannerTests() {
  for (final (window, fitting, tooHigh, limit) in [
    (_phone, [100.0, 0.0, 153.0], [100.0, 0.0, 77.0, 77.0], 253.2),
    (_short, [40.0, 0.0, 55.0], [40.0, 0.0, 28.0, 29.0], 96.0),
  ]) {
    testWidgets('in a window ${window.height} high the banners take at most '
        '$limit, and beyond that they scroll below the number of those that '
        'show', (tester) async {
      setWindow(tester, window);
      final barTop = window.height - 112;

      final stage = FrameStage(tester, banners: fitting)..showsTopBar = true;
      await stage.show();
      expect(find.textContaining('Notifications'), findsNothing);
      expect(stage.placeOf('banner 0').height, fitting.first);
      expect(stage.placeOf('banner 2').top, stage.placeOf('banner 0').bottom);
      expect(stage.placeOf('banner 2').bottom, barTop);
      expect(stage.placeOf('page').bottom, stage.placeOf('banner 0').top);

      final full = FrameStage(tester, banners: tooHigh)..showsTopBar = true;
      await full.show();
      expect(find.text('Notifications (3)'), findsOneWidget);
      expect(full.placeOf('page').bottom, closeTo(barTop - limit, 0.01));
      expect(full.placeOf('mini player').top, barTop);

      await tester.scrollUntilVisible(
        named('dismiss 3'),
        20,
        scrollable: find.descendant(
          of: find.byType(ShellBannerRegion),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      expect(await full.press('dismiss 3'), ['dismiss 3']);
    });
  }
}

void _shortWindowTests() {
  for (final scale in [1.0, 1.3, 2.0]) {
    testWidgets('at 390 x 320 with every bar and a text scale of $scale '
        'nothing overflows, and every bar can be pressed', (tester) async {
      setWindow(tester, _short);
      setTextScale(tester, scale);
      final stage = FrameStage(tester, banners: [80, 80, 80])
        ..showsTopBar = true
        ..queueCount = 7;

      await stage.show();

      expect(tester.takeException(), isNull);
      for (final name in ['settings', 'bell', 'track', 'pause']) {
        expect(await stage.press(name), [
          name == 'track' ? 'open player' : name,
        ]);
      }
      _expectWholeTabs(tester);

      stage.selectBar.value = 126;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(stage.placeOf('page').height, greaterThanOrEqualTo(48));
      expect(find.text('Notifications (3)').hitTestable(), findsOneWidget);
      for (final name in ['settings', 'bell', 'add']) {
        expect(await stage.press(name), [name]);
      }
      _expectWholeTabs(tester);
    });
  }

  for (final (showsTopBar, pageHeight) in [(false, 48.0), (true, 34.0)]) {
    testWidgets('at 390 x 320 with safe areas, a page bar and '
        '${showsTopBar ? 'a' : 'no'} top bar the banners take only what the '
        'page can spare', (tester) async {
      setWindow(
        tester,
        _short,
        safeArea: const EdgeInsets.only(top: 24, bottom: 24),
      );
      final stage = FrameStage(tester, banners: [80, 80])
        ..showsTopBar = showsTopBar
        ..queueCount = 7
        ..selectBar.value = 126;

      await stage.show();

      expect(tester.takeException(), isNull);
      expect(stage.placeOf('page').height, pageHeight);
      expect(await stage.press('add'), ['add']);
      _expectWholeTabs(tester);
    });
  }
}

/// Expects that every tab can be pressed and that none cuts its name.
void _expectWholeTabs(WidgetTester tester) {
  for (final label in ['Home', 'Library', 'Search', 'Queue 7']) {
    final name = find.text(label);
    expect(name.hitTestable(), findsOneWidget, reason: label);
    expect(tester.getRect(name).bottom, lessThanOrEqualTo(320));
    final target = tester.getRect(
      find.ancestor(of: name, matching: find.byType(Pressable)),
    );
    expect(
      tester.getRect(name).bottom,
      lessThanOrEqualTo(target.bottom),
      reason: '$label is not cut',
    );
  }
}

void _safeAreaTests() {
  testWidgets('the safe areas at the top and the bottom are kept clear once', (
    tester,
  ) async {
    final stage = FrameStage(tester, banners: [40]);
    Future<double> pageTopWith(EdgeInsets safeArea) async {
      setWindow(tester, _phone, safeArea: safeArea);
      await stage.show();
      return stage.placeOf('page').top;
    }

    const safeArea = EdgeInsets.only(top: 47, bottom: 34);
    expect(await pageTopWith(safeArea), 47);

    expect(stage.placeOf('page').bottom, 658);
    expect(stage.placeOf('dismiss 0'), const Rect.fromLTRB(0, 658, 390, 698));
    expect(stage.placeOf('pause'), const Rect.fromLTRB(195, 698, 390, 754));
    expect(tester.getRect(find.text('Home')).top, greaterThan(754));
    expect(tester.getRect(find.text('Home')).bottom, lessThan(810));
    expect(stage.bottomHeights.last, 186);
    expect(stage.area.clearHeights.value, (bar: 146.0, tabs: 90.0));

    stage.showsTopBar = true;
    final barHeight = await pageTopWith(EdgeInsets.zero);
    expect(await pageTopWith(safeArea), closeTo(barHeight + 47, 0.01));
    expect(stage.placeOf('bell').top, greaterThanOrEqualTo(47));
  });

  testWidgets('the safe areas at the sides are kept clear once by the page and '
      'by every bar', (tester) async {
    setWindow(
      tester,
      const Size(844, 390),
      safeArea: const EdgeInsets.fromLTRB(47, 0, 59, 21),
    );
    final stage = FrameStage(tester, banners: [40])..showsTopBar = true;
    await stage.show();

    void expectBetween(String left, String right) {
      expect(stage.placeOf(left).left, 47, reason: left);
      expect(stage.placeOf(right).right, 785, reason: right);
    }

    expectBetween('page', 'page');
    expectBetween('dismiss 0', 'dismiss 0');
    expectBetween('track', 'pause');
    expect(stage.placeOf('bell').right, inInclusiveRange(785 - 24, 785));
    expect(await stage.pressAt(const Offset(49, 330)), ['tab home']);
    expect(await stage.pressAt(const Offset(783, 330)), ['tab queue']);
    for (final tab in ShellTab.values) {
      final name = tester.getRect(find.text(tab.label));
      expect(name.left, greaterThan(47), reason: tab.name);
      expect(name.right, lessThan(785), reason: tab.name);
    }

    stage.selectBar.value = 60;
    await tester.pumpAndSettle();
    expectBetween('add', 'add');
  });
}
