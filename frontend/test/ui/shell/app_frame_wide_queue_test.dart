import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/shell/queue_place.dart';

import '../../helpers/album_destination.dart';
import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../design/buttons.dart';
import 'app_frame_stage.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

void main() {
  setUpAll(loadAppFonts);

  _dockTests();
  _placeTests();
  _queueTabTests();
  _manyStepsTests();
}

ButtonKind _kindOfQueueButton(WidgetTester tester) =>
    tester.widget<Button>(buttonNamed('Queue')).kind;

void _dockTests() {
  testWidgets('the queue is closed at first; opened it stands beside a '
      'narrower page, which stays wide and is not made anew', (tester) async {
    setWindow(tester, _desktop);
    final stage = FrameStage(tester);
    await stage.show();
    void expectClosed() {
      expect(named('docked queue'), findsNothing);
      expect(stage.placeOf('page').width, 1280);
      expect(stage.layoutInPage.atLeast(.wide), isTrue);
      expect(_kindOfQueueButton(tester), ButtonKind.outlined);
    }

    expectClosed();
    final page = stage.placeOf('page');
    expect(page.bottom, 738);

    await stage.openQueue(isOpen: true);
    expect(stage.placeOf('page').left, 0);
    expect(stage.placeOf('page').right, 866);
    expect(stage.placeOf('page').height, page.height);
    expect(stage.layoutInPage.atLeast(.wide), isTrue);
    expect(
      stage.placeOf('docked queue'),
      Rect.fromLTRB(866, page.top, 1280, 738),
    );
    expect(await stage.press('hide'), ['hide']);
    expect(await stage.press('play'), ['play']);
    expect(_kindOfQueueButton(tester), ButtonKind.primary);

    await stage.openQueue(isOpen: false);
    expectClosed();
    expect(stage.pagesMade, 1);
  });

  for (final (width, isDocked) in [
    (1000.0, false),
    (1173.0, false),
    (1174.0, true),
  ]) {
    testWidgets('in a window $width wide an open queue is '
        '${isDocked ? 'docked beside a page of 760' : 'not docked'}', (
      tester,
    ) async {
      setWindow(tester, Size(width, 800));
      final stage = FrameStage(tester);
      stage.isQueueOpen.value = true;
      await stage.show();

      expect(named('docked queue'), isDocked ? findsOneWidget : findsNothing);
      expect(stage.placeOf('page').width, isDocked ? 760 : width);
      expect(stage.layoutInPage.atLeast(.wide), isTrue);
      expect(
        _kindOfQueueButton(tester),
        isDocked ? ButtonKind.primary : ButtonKind.outlined,
      );
    });
  }

  testWidgets('a safe area at the left is no room for the page beside the '
      'docked queue', (tester) async {
    const safeArea = EdgeInsets.only(left: 30);
    setWindow(tester, const Size(1203, 800), safeArea: safeArea);
    final stage = FrameStage(tester);
    stage.isQueueOpen.value = true;
    await stage.show();
    expect(named('docked queue'), findsNothing);
    expect(stage.queuePlaces.last, QueuePlace.none);

    setWindow(tester, const Size(1204, 800), safeArea: safeArea);
    await tester.pumpAndSettle();
    expect(named('docked queue'), findsOneWidget);
    expect(stage.queuePlaces.last, QueuePlace.docked);
    expect(stage.placeOf('page').width, 760);
  });
}

void _placeTests() {
  testWidgets('the frame tells where the queue has a place at first and after '
      'each change, whether the queue is open or not', (tester) async {
    setWindow(tester, _desktop);
    final stage = FrameStage(tester);
    await stage.show();
    expect(stage.queuePlaces, [QueuePlace.docked]);

    await stage.openQueue(isOpen: true);
    await stage.openQueue(isOpen: false);
    expect(stage.queuePlaces, hasLength(1), reason: 'it is the same place');

    for (final (width, place) in [
      (1173.0, QueuePlace.none),
      (1000.0, QueuePlace.none),
      (999.0, QueuePlace.tab),
      (390.0, QueuePlace.tab),
      (1174.0, QueuePlace.docked),
    ]) {
      setWindow(tester, Size(width, 800));
      await tester.pumpAndSettle();
      expect(stage.queuePlaces.last, place, reason: '$width');
    }
    expect(stage.queuePlaces, hasLength(4), reason: 'none is told twice');
  });
}

/// Gives the window [size] and expects a page in every frame that is drawn
/// until nothing changes.
Future<void> _resize(WidgetTester tester, FrameStage stage, Size size) async {
  setWindow(tester, size);
  do {
    await tester.pump();
    expect(tester.takeException(), isNull);
    final pages = [
      for (final tab in ShellTab.values)
        if (named('page of ${tab.name}').evaluate().isNotEmpty) tab,
    ];
    expect(pages, hasLength(1));
    expect(stage.placeOf('page').shortestSide, greaterThan(300));
  } while (tester.binding.hasScheduledFrame);
}

void _expectHomeTab(WidgetTester tester, FrameStage stage) {
  expect(stage.tab, ShellTab.home);
  expect(named('page of home'), findsOneWidget);
  expect(named('docked queue'), findsNothing);
  expect(find.text('Queue').hitTestable(), findsOneWidget, reason: 'its tab');
}

void _queueTabTests() {
  testWidgets('a window that grows with the Queue tab shown goes to Home and '
      'asks once for the docked queue; when it shrinks again Home is shown', (
    tester,
  ) async {
    setWindow(tester, _phone);
    final stage = FrameStage(tester)..tab = .queue;
    await stage.show();
    expect(named('page of queue'), findsOneWidget);

    await _resize(tester, stage, _desktop);
    expect(stage.heard, ['ask for the queue']);
    expect(stage.placeWhenAsked, QueuePlace.docked);
    expect(named('page of home'), findsOneWidget);
    expect(named('docked queue'), findsOneWidget);

    await _resize(tester, stage, _phone);
    _expectHomeTab(tester, stage);
    expect(stage.heard, ['ask for the queue']);
    expect(stage.pagesMade, 1);
  });

  testWidgets('a window that grows with a page open on the Queue tab takes it '
      'to Home, closes the sheet over it and asks for no queue', (
    tester,
  ) async {
    setWindow(tester, _phone);
    final stage = FrameStage(tester)
      ..navigation.open(albumDestination(3), tab: .queue);
    await stage.show();
    await stage.openSheet();
    stage.heard.clear();

    await _resize(tester, stage, _desktop);
    expect(stage.heard, ['cancel']);
    expect(stage.tab, ShellTab.home);
    final navigation = stage.container.read(navigationProvider);
    expect(navigation.pages, [albumDestination(3)]);
    expect(navigation.stackOf(.queue), isEmpty);
    expect(named('docked queue'), findsNothing);
  });

  testWidgets('a window that grows with a sheet open on the Queue tab closes '
      'the sheet before it goes to Home', (tester) async {
    setWindow(tester, _phone);
    final stage = FrameStage(tester)..tab = .queue;
    await stage.show();
    await stage.openSheet();
    stage.heard.clear();

    await _resize(tester, stage, _desktop);
    expect(stage.heard, ['cancel', 'ask for the queue']);
    expect(stage.tab, ShellTab.home);
    expect(await stage.press('play'), ['play']);
  });

  testWidgets('a window that grows with the Queue tab shown, has its queue '
      'closed and shrinks shows Home, and Home again when it grows', (
    tester,
  ) async {
    setWindow(tester, _phone);
    final stage = FrameStage(tester)..tab = .queue;
    await stage.show();

    await _resize(tester, stage, _desktop);
    await stage.openQueue(isOpen: false);
    await _resize(tester, stage, _phone);
    _expectHomeTab(tester, stage);

    await _resize(tester, stage, _desktop);
    expect(stage.tab, ShellTab.home);
    expect(named('docked queue'), findsNothing);
    expect(stage.heard, ['ask for the queue']);
  });

  testWidgets('a wide frame leaves the Queue tab also when it starts with it, '
      'when it is selected later and where the queue has no place', (
    tester,
  ) async {
    setWindow(tester, const Size(1000, 800));
    final stage = FrameStage(tester)..tab = .queue;
    await stage.show();
    expect(stage.tab, ShellTab.home);
    expect(stage.heard, ['ask for the queue']);
    expect(stage.placeWhenAsked, QueuePlace.none);
    expect(named('docked queue'), findsNothing);

    stage.tab = .library;
    await tester.pumpAndSettle();
    expect(stage.tab, ShellTab.library);
    expect(stage.heard, hasLength(1));

    stage.tab = .queue;
    await tester.pumpAndSettle();
    expect(stage.tab, ShellTab.home);
    expect(stage.heard, ['ask for the queue', 'ask for the queue']);
  });
}

void _manyStepsTests() {
  testWidgets('over many changes of the window, the tab, the queue and the '
      'bars the page has the room that is left, and the frame tells what its '
      'bars take', (tester) async {
    final random = Random(7);
    T oneOf<T>(List<T> values) => values[random.nextInt(values.length)];

    var width = 1280.0;
    setWindow(tester, Size(width, 800));
    final stage = FrameStage(tester, banners: [0, 0]);
    await stage.show();

    for (var step = 0; step < 120; step++) {
      switch (random.nextInt(5)) {
        case 0:
          width = oneOf([390, 999, 1000, 1173, 1174, 1280, 1700]);
          setWindow(tester, Size(width, 800));
        case 1:
          stage.tab = oneOf(ShellTab.values);
        case 2:
          stage.isQueueOpen.value = random.nextBool();
        case 3:
          stage.selectBar.value = oneOf([null, 74, 126]);
        default:
          oneOf(stage.banners).value = oneOf([0, 58, 90]);
      }
      await tester.pumpAndSettle();

      final reason = 'step $step';
      final isWide = width >= 1000;
      final isDocked = stage.isQueueOpen.value && width >= 1174;
      if (isWide) expect(stage.tab, isNot(ShellTab.queue), reason: reason);
      expect(
        named('docked queue'),
        isDocked ? findsOneWidget : findsNothing,
        reason: reason,
      );
      expect(stage.placeOf('page').width, isDocked ? width - 414 : width);

      final bar = isWide
          ? stage.selectBar.value ?? 62
          : 56 + (stage.selectBar.value ?? stage.miniPlayer.value);
      final banners = stage.banners.fold(0.0, (sum, each) => sum + each.value);
      final clear = stage.area.clearHeights.value;
      expect(clear.bar, closeTo(bar, 0.01), reason: reason);
      expect(clear.tabs, isWide ? 0 : 56, reason: reason);
      expect(stage.bottomHeights.last, closeTo(bar + banners, 0.01));
      expect(
        stage.placeOf('page').bottom,
        closeTo(800 - bar - banners, 0.01),
        reason: reason,
      );
    }
    expect(stage.pagesMade, 1);
  });
}
