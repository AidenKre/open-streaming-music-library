import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/app_mark.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/shell/shell_banner_region.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import '../design/buttons.dart';
import 'app_frame_stage.dart';

const _desktop = Size(1280, 800);

void main() {
  setUpAll(loadAppFonts);

  _buttonTests();
  _pageBarTests();
  _panelTests();
  _bannerTests();
  _roomTests();
}

Future<List<String>> _press(
  WidgetTester tester,
  FrameStage stage,
  String label,
) => stage.pressAt(tester.getCenter(buttonNamed(label)));

void _buttonTests() {
  testWidgets('beside the controls of the player the bottom bar has the '
      'buttons Now playing and Queue, with the number of tracks if there are '
      'any, and each press is told', (tester) async {
    setWindow(tester, _desktop);
    final stage = FrameStage(tester);

    for (final (count, queue) in [
      (null, 'Queue'),
      (0, 'Queue'),
      (7, 'Queue 7'),
    ]) {
      stage.queueCount = count;
      await stage.show();
      final spoken = spokenLabels(tester);
      expect(spoken.sublist(spoken.indexOf('pause') + 1), [
        'Now playing',
        queue,
      ]);
      expect(await _press(tester, stage, 'Now playing'), ['now playing']);
      expect(await _press(tester, stage, queue), ['queue']);
    }

    await stage.openQueue(isOpen: true);
    expect(await _press(tester, stage, 'Queue 7'), ['queue']);
    expect(await stage.press('track'), ['open player']);
    expect(await stage.press('pause'), ['pause']);
    expect(named('mini player'), findsNothing);

    final controls = stage.placeOf('controls');
    expect(controls.top, 738);
    expect(controls.bottom, 800);
    expect(
      controls.right,
      lessThanOrEqualTo(tester.getRect(buttonNamed('Now playing')).left),
    );
  });

  testWidgets('while nothing plays there is no button Now playing, and Queue '
      'is a quiet one that can be pressed, also beside the docked queue', (
    tester,
  ) async {
    setWindow(tester, _desktop);
    final stage = FrameStage(tester)..isPlaying = false;
    await stage.show();

    for (final isOpen in [false, true]) {
      await stage.openQueue(isOpen: isOpen);
      expect(named('docked queue'), isOpen ? findsOneWidget : findsNothing);
      expect(buttonNamed('Now playing'), findsNothing);
      final queue = buttonNamed('Queue');
      expect(tester.widget<Button>(queue).kind, ButtonKind.quiet);
      expect(await _press(tester, stage, 'Queue'), ['queue']);
    }
  });
}

void _pageBarTests() {
  testWidgets('the bar of a page takes the place of the whole bottom bar until '
      'the page goes', (tester) async {
    setWindow(tester, _desktop);
    final stage = FrameStage(tester);
    await stage.show();
    stage.selectBar.value = 74;
    await tester.pumpAndSettle();

    expect(stage.placeOf('select bar'), const Rect.fromLTRB(0, 726, 1280, 800));
    expect(stage.placeOf('page').bottom, 726);
    for (final label in ['Now playing', 'Queue']) {
      expect(buttonNamed(label).hitTestable(), findsNothing, reason: label);
    }
    expect(stage.canPress('controls'), isFalse);
    expect(await stage.press('add'), ['add']);

    stage.isPageOpen.value = false;
    await tester.pumpAndSettle();
    expect(named('select bar'), findsNothing);
    expect(await _press(tester, stage, 'Now playing'), ['now playing']);
    expect(await stage.press('pause'), ['pause']);
  });
}

void _panelTests() {
  testWidgets('Now playing, Queue and a tap that opens the player first close '
      'an open sheet, and do nothing more while it may not be left; the '
      'controls leave it open', (tester) async {
    setWindow(tester, _desktop);
    final stage = FrameStage(tester);
    await stage.show();
    Future<List<String>> pressTrack() => stage.press('track');
    final presses = {
      'now playing': () => _press(tester, stage, 'Now playing'),
      'queue': () => _press(tester, stage, 'Queue'),
      'open player': pressTrack,
    };

    for (final MapEntry(key: told, value: press) in presses.entries) {
      var mayBeLeft = false;
      await stage.openSheet(mayBeLeft: () => mayBeLeft);
      expect(await stage.press('pause'), ['pause']);
      expect(await press(), ['cancel'], reason: told);

      mayBeLeft = true;
      expect(await press(), ['cancel', told]);
      expect(await press(), [told], reason: 'it is closed');
    }
  });

  testWidgets('a sheet covers the top bar, the page, the banners and the '
      'docked queue, and leaves the bottom bar clear', (tester) async {
    setWindow(tester, _desktop);
    final stage = FrameStage(tester, banners: [40]);
    await stage.show();
    await stage.openQueue(isOpen: true);
    expect(stage.area.clearHeights.value, (bar: 62.0, tabs: 0.0));

    const covered = ['settings', 'bell', 'shuffle', 'play', 'dismiss 0'];
    final link = tester.getCenter(find.text('Library'));
    final sheet = await stage.openSheet();
    for (final name in [...covered, 'hide']) {
      expect(await stage.press(name), isEmpty, reason: name);
    }
    expect(await stage.pressAt(link), isEmpty);

    sheet.leave();
    await tester.pumpAndSettle();
    for (final name in [...covered, 'hide']) {
      expect(await stage.press(name), [name]);
    }
    expect(await stage.pressAt(link), ['tab library']);
  });

  testWidgets('a sheet opened from the docked queue covers the page and is '
      'closed by Now playing', (tester) async {
    setWindow(tester, _desktop);
    final stage = FrameStage(tester);
    await stage.show();
    await stage.openQueue(isOpen: true);

    final area = stage.areaAt('hide');
    expect(area, same(stage.area));
    expect(area.clearHeights.value, (bar: 62.0, tabs: 0.0));

    await stage.openSheet(from: 'hide');
    expect(await stage.press('play'), isEmpty);
    expect(await _press(tester, stage, 'Now playing'), [
      'cancel',
      'now playing',
    ]);
    expect(await stage.press('play'), ['play']);
  });
}

void _bannerTests() {
  testWidgets('the banners stand in the right column of the page, above the '
      'bottom bar, also beside the docked queue', (tester) async {
    setWindow(tester, _desktop);
    final stage = FrameStage(tester, banners: [58, 0, 44]);
    await stage.show();
    final region = find.byType(ShellBannerRegion);

    expect(stage.placeOf('banner 0'), const Rect.fromLTRB(880, 636, 1216, 694));
    expect(stage.placeOf('banner 2'), const Rect.fromLTRB(880, 694, 1216, 738));
    expect(tester.getRect(region).left, greaterThanOrEqualTo(880));
    expect(stage.placeOf('page').width, 1280);
    expect(await stage.press('dismiss 2'), ['dismiss 2']);

    await stage.openQueue(isOpen: true);
    expect(stage.placeOf('banner 0'), const Rect.fromLTRB(556, 636, 840, 694));
    expect(stage.placeOf('banner 2'), const Rect.fromLTRB(556, 694, 840, 738));
    expect(tester.getRect(region).left, greaterThanOrEqualTo(433));
    expect(tester.getRect(region).right, lessThanOrEqualTo(866));
    expect(await stage.press('dismiss 0'), ['dismiss 0']);
  });

  testWidgets('the banners take at most 240 of 800 pixels, and beyond that '
      'they scroll below the number of those that show', (tester) async {
    setWindow(tester, _desktop);
    final fitting = FrameStage(tester, banners: [100, 0, 140]);
    await fitting.show();
    expect(find.textContaining('Notifications'), findsNothing);
    expect(fitting.placeOf('banner 0').top, 498);
    expect(fitting.bottomHeights.last, 302);

    // A new frame, as one that stays tells only a height that has changed.
    await tester.pumpWidget(const SizedBox());
    final full = FrameStage(tester, banners: [100, 0, 71, 70]);
    await full.show();
    expect(find.text('Notifications (3)').hitTestable(), findsOneWidget);
    expect(full.bottomHeights.last, closeTo(302, 0.01));
    expect(full.placeOf('page').bottom, closeTo(498, 0.01));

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

void _roomTests() {
  testWidgets('the keyboard hides the banners and the bottom bar of a wide '
      'frame, and in a low window the top bar, while the page keeps what is '
      'typed', (tester) async {
    setWindow(tester, _desktop);
    final stage = FrameStage(tester, banners: [40]);
    await stage.show();
    await stage.openQueue(isOpen: true);
    stage.focus.requestFocus();
    await tester.pump();
    await tester.enterText(find.byType(EditableText), 'mira');

    for (final (height, left, hasTopBar) in [
      (800.0, 500.0, true),
      (400.0, 90.0, false),
    ]) {
      setWindow(tester, Size(1280, height), keyboard: height - left);
      await tester.pumpAndSettle();

      expect(stage.canPress('dismiss 0'), isFalse);
      expect(buttonNamed('Now playing').hitTestable(), findsNothing);
      expect(stage.canPress('bell'), hasTopBar, reason: '$left');
      expect(stage.placeOf('page').bottom, left);
      expect(stage.placeOf('docked queue').bottom, left);
      expect(stage.bottomHeights.last, 0);
    }
    expect(stage.typed.text, 'mira');
    expect(stage.focus.hasFocus, isTrue);
    expect(stage.pagesMade, 1);

    setWindow(tester, _desktop);
    await tester.pumpAndSettle();
    expect(await _press(tester, stage, 'Now playing'), ['now playing']);
    expect(stage.bottomHeights.last, 102);
  });

  testWidgets('every part of a wide frame keeps clear of the safe areas once', (
    tester,
  ) async {
    setWindow(
      tester,
      _desktop,
      safeArea: const EdgeInsets.fromLTRB(30, 24, 50, 20),
    );
    final stage = FrameStage(tester);
    await stage.show();

    final pageTop = stage.placeOf('page').top;
    expect(tester.getRect(find.byType(AppMark)).left, greaterThan(30));
    expect(stage.placeOf('bell').top, greaterThanOrEqualTo(24));
    expect(stage.placeOf('connection').right, lessThanOrEqualTo(1230));
    expect(stage.placeOf('page'), Rect.fromLTRB(30, pageTop, 1230, 718));
    expect(stage.placeOf('controls').top, 718);
    expect(stage.placeOf('controls').bottom, 780);
    expect(stage.placeOf('controls').left, greaterThanOrEqualTo(30));
    expect(tester.getRect(buttonNamed('Queue')).right, lessThanOrEqualTo(1230));
    expect(stage.bottomHeights.last, 82);
    expect(stage.area.clearHeights.value, (bar: 82.0, tabs: 0.0));

    await stage.openQueue(isOpen: true);
    expect(stage.placeOf('page'), Rect.fromLTRB(30, pageTop, 866, 718));
    expect(stage.placeOf('hide').topRight, Offset(1230, pageTop));

    setWindow(tester, _desktop);
    await tester.pumpAndSettle();
    expect(stage.placeOf('page').top, closeTo(pageTop - 24, 0.01));
  });

  testWidgets('in a window 1000 wide and 320 high with a text scale of 130% '
      'nothing overflows, and every bar can be pressed', (tester) async {
    setWindow(tester, const Size(1000, 320));
    setTextScale(tester, 1.3);
    final stage = FrameStage(tester, banners: [80, 80, 80])..queueCount = 48000;
    await stage.show();

    expect(tester.takeException(), isNull);
    expect(find.text('Notifications (3)').hitTestable(), findsOneWidget);
    expect(stage.placeOf('page').height, greaterThanOrEqualTo(48));
    expect(await stage.press('bell'), ['bell']);
    expect(await _press(tester, stage, 'Now playing'), ['now playing']);
    expect(await _press(tester, stage, 'Queue 48000'), ['queue']);
    expect(await stage.press('pause'), ['pause']);
    expect(tester.getRect(buttonNamed('Queue 48000')).height, closeTo(44, 0.1));
  });
}
