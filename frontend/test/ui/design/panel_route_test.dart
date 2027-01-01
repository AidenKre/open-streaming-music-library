import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'panel_stage.dart';

void main() {
  _cancelTests();
  _lockTests();
  _doublePressTests();
  _stackTests();
  _edgeTests();
  _scrimColourTests();
  _screenReaderTests();
  _areaTests();
  _keyTests();
  _focusTests();
  _roomTests();
  _placeTests();
  _surroundingsTests();
}

void _cancelTests() {
  testWidgets('back, Escape, a press on the scrim and the dismiss of a screen '
      'reader each cancel the panel, and the focus is back on what opened it', (
    tester,
  ) async {
    final stage = PanelStage(tester);
    await stage.show();

    for (final MapEntry(key: way, value: cancel) in cancels.entries) {
      await stage.open(stage.panelOf(['first']));
      expect(stage.shows('first'), isTrue, reason: way);
      expect(stage.focused, isNot('opener'), reason: way);

      await cancel(tester);
      await tester.pumpAndSettle();

      expect(stage.shows('first'), isFalse, reason: way);
      expect(stage.answers, [null], reason: way);
      expect(stage.focused, 'opener', reason: way);
      stage.answers.clear();
    }
    expect(stage.parts.reports, isEmpty);
  });
}

/// A panel with [name] that may be left while [mayBeLeft] is true, and tells
/// [asked] each time somebody tried.
WidgetBuilder _lockable(
  PanelStage stage,
  String name, {
  required ValueNotifier<bool> mayBeLeft,
  VoidCallback? asked,
}) =>
    (context) => ValueListenableBuilder(
      valueListenable: mayBeLeft,
      builder: (context, canPop, _) => PopScope(
        canPop: canPop,
        onPopInvokedWithResult: (didPop, _) => didPop ? null : asked?.call(),
        child: stage.panelOf([name])(context),
      ),
    );

void _lockTests() {
  testWidgets('a panel that may not be left hears of every try and stays, '
      'also when its area closes, until it may', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    final mayBeLeft = ValueNotifier(false);
    addTearDown(mayBeLeft.dispose);
    var tries = 0;
    await stage.open(
      _lockable(stage, 'sending', mayBeLeft: mayBeLeft, asked: () => tries++),
    );

    for (final (index, MapEntry(key: way, value: cancel))
        in cancels.entries.indexed) {
      await cancel(tester);
      await tester.pumpAndSettle();
      expect(stage.shows('sending'), isTrue, reason: way);
      expect(tries, index + 1, reason: way);
    }
    expect(stage.area.close(), isFalse);
    await tester.pumpAndSettle();
    expect(stage.shows('sending'), isTrue);
    expect(stage.area.pageCover.value, PageCover.blurred);

    mayBeLeft.value = true;
    await tester.pump();
    expect(stage.area.close(), isTrue);
    await tester.pumpAndSettle();
    expect(stage.shows('sending'), isFalse);
    expect(stage.answers, [null]);
  });

  testWidgets('an area that closes takes the panels above and below one that '
      'may not be left, and leaves that one', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    final mayBeLeft = ValueNotifier(false);
    addTearDown(mayBeLeft.dispose);
    await stage.open(stage.panelOf(['below']));
    await stage.open(
      _lockable(stage, 'sending', mayBeLeft: mayBeLeft),
      from: 'below',
    );
    await stage.open(stage.panelOf(['above']), from: 'sending');

    expect(stage.area.close(), isFalse);
    await tester.pumpAndSettle();

    expect(stage.shows('above'), isFalse);
    expect(stage.shows('sending'), isTrue);
    expect(stage.shows('below'), isFalse);
    expect(stage.answers, [null, null]);
  });
}

void _doublePressTests() {
  for (final (moment, betweenPresses) in <(String, bool)>[
    ('before the next frame', false),
    ('during the closing', true),
  ]) {
    testWidgets('a second press on the scrim $moment closes nothing more and '
        'reaches nothing behind', (tester) async {
      final stage = PanelStage(tester);
      await stage.show();
      await stage.open(stage.panelOf(['lower']));
      await stage.open(stage.panelOf(['upper']), from: 'lower');
      Future<void> pressTwice() async {
        await tester.tapAt(onScrim);
        if (betweenPresses) await tester.pump();
        await tester.tapAt(onScrim);
        await tester.pumpAndSettle();
      }

      await pressTwice();
      expect(stage.shows('upper'), isFalse);
      expect(stage.shows('lower'), isTrue);
      expect(stage.answers, [null]);

      await pressTwice();
      expect(stage.shows('lower'), isFalse);
      expect(stage.answers, [null, null]);
      expect(stage.parts.reports, isEmpty);
    });
  }
}

void _stackTests() {
  testWidgets('back closes only the top panel, and the one below it has the '
      'focus and is read again', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    await stage.open(stage.panelOf(['Keep', 'Delete']));
    await stage.focus('Delete');
    await stage.open(stage.panelOf(['Really']), from: 'Delete');
    expect(stage.spoken, {'Really', 'player', 'tabs'});

    await goBack(tester);
    expect(stage.shows('Really'), isFalse);
    expect(stage.focused, 'Delete');
    expect(stage.spoken, {'Keep', 'Delete', 'player', 'tabs'});

    await goBack(tester);
    expect(stage.shows('Delete'), isFalse);
    expect(stage.focused, 'opener');
  });

  testWidgets('a panel that a panel opens leaves the bar clear too, and gives '
      'what it is closed with', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    await stage.open(stage.panelOf(['lower']));
    await stage.open(stage.panelOf(['upper']), from: 'lower');

    await stage.pressAt(tester.getCenter(named('player')));
    expect(stage.parts.reports, ['player: tap']);
    expect(stage.shows('upper'), isTrue);

    Navigator.of(stage.contextOf('upper')).pop('Delete');
    await tester.pumpAndSettle();
    expect(stage.answers, ['Delete']);
    expect(stage.shows('lower'), isTrue);
  });
}

void _edgeTests() {
  for (final (place, edge, below) in const [
    (PanelPlace.centred, 732.0, 'player'),
    (PanelPlace.bottom, 788.0, 'tabs'),
  ]) {
    testWidgets('below the scrim of a ${place.name} panel a press reaches the '
        'bar and leaves the panel open, just above it it cancels', (
      tester,
    ) async {
      final stage = PanelStage(tester);
      await stage.show();
      await stage.open(stage.panelOf(['first']), place: place);

      await stage.pressAt(Offset(20, edge + 1));
      await stage.pressAt(Offset(20, edge + 1), kind: PointerDeviceKind.mouse);
      expect(stage.parts.reports, ['$below: tap', '$below: tap']);
      expect(stage.shows('first'), isTrue);

      await stage.pressAt(Offset(20, edge - 1));
      expect(stage.shows('first'), isFalse);
      expect(stage.parts.reports, hasLength(2));
    });
  }

  testWidgets('the scrim of an open panel follows the bar, and covers the '
      'window while the bar is covered', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    await stage.open(stage.panelOf(['first']));

    stage.area.setHeights(bar: 148, tabs: 56);
    await tester.pump();
    await stage.pressAt(const Offset(20, 844 - 147));
    expect(stage.shows('first'), isTrue);

    stage.area.setBarCovered(true);
    await tester.pump();
    await stage.pressAt(const Offset(20, 842));
    expect(stage.shows('first'), isFalse);
    expect(stage.parts.reports, isEmpty);
  });

  testWidgets('without a frame the scrim covers the whole window, and a '
      'screen reader finds only the panel', (tester) async {
    final stage = PanelStage(tester);
    await stage.show(heights: null);
    for (final corner in const [Offset(2, 2), Offset(388, 842)]) {
      await stage.open(stage.panelOf(['first']));
      expect(stage.spoken, {'first'});

      await stage.pressAt(corner);
      expect(stage.shows('first'), isFalse, reason: '$corner');
    }
    expect(stage.parts.reports, isEmpty);
  });
}

void _scrimColourTests() {
  // What is left of white under the dark ground (9 of 255) and of black under
  // the light one (255), at the density of each scrim.
  for (final (theme, tokens, ground, place, edge, dimmed) in const [
    ('dark', OsmlTokens.dark, 0xFFFFFFFF, PanelPlace.centred, 732.0, 58),
    ('dark', OsmlTokens.dark, 0xFFFFFFFF, PanelPlace.bottom, 788.0, 78),
    ('light', OsmlTokens.light, 0xFF000000, PanelPlace.centred, 732.0, 204),
    ('light', OsmlTokens.light, 0xFF000000, PanelPlace.bottom, 788.0, 204),
  ]) {
    testWidgets('the $theme scrim of a ${place.name} panel dims the window '
        'down to its edge and nothing below', (tester) async {
      final stage = PanelStage(tester);
      await stage.show(tokens: tokens, ground: Color(ground));
      await stage.open(stage.panelOf(['first']), place: place);

      final [top, above, below] = await stage.coloursAt([
        const Offset(380, 10),
        Offset(20, edge - 2),
        Offset(20, edge + 1),
      ]);

      expect(top.r * 255, closeTo(dimmed, 1.5));
      expect(above.r * 255, closeTo(dimmed, 1.5));
      expect(below, Color(ground));
    });
  }

  testWidgets('the scrim of a panel that a sheet from the bottom opened covers '
      'all of that sheet', (tester) async {
    const ground = Color(0xFFFFFFFF);
    final stage = PanelStage(tester);
    await stage.show(ground: ground);
    await stage.open(stage.panelOf(['menu']), place: PanelPlace.bottom);
    await stage.open(stage.panelOf(['question']), from: 'menu');

    final [abovePlayer, overPlayer, tabs] = await stage.coloursAt(const [
      Offset(20, 700),
      Offset(20, 760),
      Offset(20, 789),
    ]);

    expect(overPlayer, abovePlayer);
    expect(tabs, ground);
  });
}

void _screenReaderTests() {
  testWidgets('behind a panel a screen reader finds the bar and not the page', (
    tester,
  ) async {
    final stage = PanelStage(tester);
    await stage.show();
    expect(stage.spoken, {'page', 'opener', 'player', 'tabs'});

    await stage.open(stage.panelOf(['first']));
    expect(stage.spoken, {'first', 'player', 'tabs'});
    tester.semantics.tap(find.semantics.byLabel('player'));
    await tester.pumpAndSettle();
    expect(stage.parts.reports, ['player: tap']);
    expect(stage.shows('first'), isTrue);

    await goBack(tester);
    expect(stage.spoken, {'page', 'opener', 'player', 'tabs'});
  });

  testWidgets(
    'while a panel from the bottom lies over the mini player a screen '
    'reader finds the tabs and not the player',
    (tester) async {
      final stage = PanelStage(tester);
      await stage.show();

      await stage.open(stage.panelOf(['first']), place: PanelPlace.bottom);
      expect(stage.spoken, {'first', 'tabs'});
      await stage.open(stage.panelOf(['second']), from: 'first');
      expect(stage.spoken, {'second', 'tabs'});

      await goBack(tester);
      await goBack(tester);
      expect(stage.spoken, {'page', 'opener', 'player', 'tabs'});
    },
  );
}

/// Opens the panel 'lower' and above it 'sending', which may not be left.
Future<void> _openWithOneThatMayNotBeLeftAbove(PanelStage stage) async {
  final mayBeLeft = ValueNotifier(false);
  addTearDown(mayBeLeft.dispose);
  await stage.open(stage.panelOf(['lower']));
  await stage.open(
    _lockable(stage, 'sending', mayBeLeft: mayBeLeft),
    from: 'lower',
  );
}

void _areaTests() {
  testWidgets('the page is blurred behind a centred panel and sharp behind one '
      'from the bottom, until that has gone, however it goes', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    final leave = <void Function(BuildContext context)>[
      (context) => Navigator.of(context).pop(),
      (context) =>
          Navigator.of(context).removeRoute(ModalRoute.of<Object?>(context)!),
    ];

    for (final (place, cover) in const [
      (PanelPlace.centred, PageCover.blurred),
      (PanelPlace.bottom, PageCover.sharp),
    ]) {
      for (final leavePanel in leave) {
        await stage.open(stage.panelOf(['first']), place: place);
        expect(stage.area.pageCover.value, cover);

        leavePanel(stage.contextOf('first'));
        await tester.pumpAndSettle();
        expect(stage.area.pageCover.value, PageCover.none);
      }
    }
    expect(stage.answers, [null, null, null, null]);
  });

  testWidgets('a frame that goes takes its panels along, also one that may '
      'not be left', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    await _openWithOneThatMayNotBeLeftAbove(stage);

    await stage.removeFrame();

    expect(stage.shows('sending'), isFalse);
    expect(stage.shows('lower'), isFalse);
    expect(stage.answers, [null, null]);
  });

  testWidgets('the whole tree can go while panels are open, also one that may '
      'not be left, and nothing is thrown', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    await _openWithOneThatMayNotBeLeftAbove(stage);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    expect(tester.takeException(), isNull);
  });
}

void _keyTests() {
  testWidgets('the keyboard focus stays in the panel, and a media key reaches '
      'a handler above it', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    await stage.open(stage.panelOf(['first', 'second']));
    await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);

    final visited = <String?>[];
    for (final key in const [
      LogicalKeyboardKey.tab,
      LogicalKeyboardKey.tab,
      LogicalKeyboardKey.tab,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowUp,
    ]) {
      await pressKey(tester, key);
      visited.add(stage.focused);
    }
    expect(visited.toSet(), {'first', 'second'});
    await tester.sendKeyEvent(LogicalKeyboardKey.mediaTrackNext);

    expect(
      stage.unusedKeys,
      containsAllInOrder([
        LogicalKeyboardKey.mediaPlayPause,
        LogicalKeyboardKey.mediaTrackNext,
      ]),
    );
    expect(stage.shows('first'), isTrue);
  });
}

void _focusTests() {
  testWidgets('when the part that opened the panel is gone, the page has the '
      'focus', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    await stage.open(stage.panelOf(['first']));
    await stage.removeOpener();

    await goBack(tester);

    expect(FocusScope.of(stage.contextOf('page')).hasFocus, isTrue);
    await pressKey(tester, LogicalKeyboardKey.tab);
    expect(stage.focused, 'page');
  });

  testWidgets('a panel that opens as another one closes keeps the focus', (
    tester,
  ) async {
    final stage = PanelStage(tester);
    await stage.show(heights: null);
    await stage.open(stage.panelOf(['first']));

    Navigator.of(stage.contextOf('first')).pop();
    await stage.open(stage.panelOf(['second']));
    // Tab would also go from the page into the panel.
    expect(FocusScope.of(stage.contextOf('page')).hasFocus, isFalse);

    await pressKey(tester, LogicalKeyboardKey.tab);
    expect(stage.focused, 'second');
    expect(FocusScope.of(stage.contextOf('page')).hasFocus, isFalse);
  });
}

const _roomKey = ValueKey('room');

Widget _allTheRoom(BuildContext _) => const SizedBox.expand(key: _roomKey);

void _roomTests() {
  testWidgets('a panel has the room that the bar, the safe area and the '
      'keyboard leave, also when they change while it is open', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    const safeArea = FakeViewPadding(left: 20, top: 47, right: 10, bottom: 34);
    tester.view
      ..padding = safeArea
      ..viewPadding = safeArea;
    Rect room() => tester.getRect(find.byKey(_roomKey));

    await stage.open(_allTheRoom, place: PanelPlace.bottom);
    expect(room(), const Rect.fromLTRB(20, 47, 380, 788));
    await goBack(tester);

    await stage.open(_allTheRoom);
    expect(room(), const Rect.fromLTRB(20, 47, 380, 732));

    Future<void> raiseKeyboard(double height) {
      tester.view
        ..viewInsets = FakeViewPadding(bottom: height)
        ..padding = const FakeViewPadding(left: 20, top: 47, right: 10);
      return tester.pumpAndSettle();
    }

    // One that is lower than the bar takes no more than the bar does.
    await raiseKeyboard(80);
    expect(room(), const Rect.fromLTRB(20, 47, 380, 732));
    await raiseKeyboard(336);
    expect(room(), const Rect.fromLTRB(20, 47, 380, 508));

    tester.view
      ..viewInsets = FakeViewPadding.zero
      ..padding = safeArea;
    stage.area.setBarCovered(true);
    await tester.pumpAndSettle();
    expect(room(), const Rect.fromLTRB(20, 47, 380, 810));
  });
}

void _placeTests() {
  testWidgets('a small panel stands in the middle of its room, or down on the '
      'tabs', (tester) async {
    final stage = PanelStage(tester);
    await stage.show();
    const small = SizedBox(key: _roomKey, width: 100, height: 60);

    for (final (place, rect) in const [
      (PanelPlace.centred, Rect.fromLTWH(145, 336, 100, 60)),
      (PanelPlace.bottom, Rect.fromLTWH(145, 728, 100, 60)),
    ]) {
      await stage.open((_) => small, place: place);
      expect(tester.getRect(find.byKey(_roomKey)), rect);
      await goBack(tester);
    }
  });
}

void _surroundingsTests() {
  testWidgets('in a narrow panel on a wide window the layout is the wide one '
      'and the text is held to 130%', (tester) async {
    setTextScale(tester, 2);
    final stage = PanelStage(tester);
    await stage.show(window: wideWindow, heights: wideBar);
    late bool isWide;
    late double textSize;

    await stage.open(
      (_) => SizedBox(
        width: 300,
        child: OsmlLayoutBuilder(
          builder: (context, layout) {
            isWide = layout.atLeast(.wide);
            textSize = MediaQuery.textScalerOf(context).scale(10);
            return const SizedBox(height: 100);
          },
        ),
      ),
    );

    expect(isWide, isTrue);
    expect(textSize, closeTo(13, 0.01));
  });
}
