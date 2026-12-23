import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/osml_themes.dart';
import '../../helpers/pressables.dart';

Rect _drawing(WidgetTester tester, String name) =>
    tester.getRect(named('drawing of $name'));

void main() {
  _keyboardTests();
  _ringTests();
  _pressTests();
  _abandonedPressTests();
  _targetTests();
  _mouseTests();
  _disabledTests();
  _screenReaderTests();
}

void _keyboardTests() {
  testWidgets('Enter and Space each report one tap, also when the key is '
      'held', (tester) async {
    final pressable = Pressables();
    await showPressables(tester, [pressable('play')]);
    await pressKey(tester, LogicalKeyboardKey.tab);

    for (final key in [
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
      LogicalKeyboardKey.space,
    ]) {
      pressable.reports.clear();
      await tester.sendKeyDownEvent(key);
      await tester.sendKeyRepeatEvent(key);
      await tester.sendKeyRepeatEvent(key);
      await tester.sendKeyUpEvent(key);
      await tester.pump();

      expect(pressable.reports, ['play: tap'], reason: key.keyLabel);
    }
  });

  testWidgets('the menu key and Shift+F10 report a right-click, F10 alone '
      'nothing', (tester) async {
    final pressable = Pressables();
    await showPressables(tester, [pressable('album')]);
    await pressKey(tester, LogicalKeyboardKey.tab);

    await pressKey(tester, LogicalKeyboardKey.contextMenu);
    expect(pressable.reports, ['album: right-click']);

    await pressKey(tester, LogicalKeyboardKey.f10);
    expect(pressable.reports, ['album: right-click']);

    await pressShiftF10(tester);
    expect(pressable.reports, ['album: right-click', 'album: right-click']);
  });
}

void _ringTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('in the $theme theme a ring runs along the edge of the target '
        'the keyboard is on, until a touch', (tester) async {
      final ink = tokens.color(.firstInk);
      final pressable = Pressables();
      await showPressables(tester, tokens: tokens, [
        pressable('first'),
        pressable('second'),
      ]);
      final second = targetOf(tester, 'second');
      expect(await boundsOf(tester, ink), isNull);

      await pressKey(tester, LogicalKeyboardKey.tab);
      expect(await boundsOf(tester, ink), targetOf(tester, 'first'));

      await pressKey(tester, LogicalKeyboardKey.tab);
      expect(await boundsOf(tester, ink), second);
      expect(targetOf(tester, 'second'), second);
      expect(pressable.states, {
        'first': <WidgetState>{},
        'second': {WidgetState.focused},
      });

      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      expect(await boundsOf(tester, ink), isNull);
      expect(pressable.states['second'], isEmpty);
    });
  }
}

void _pressTests() {
  testWidgets('a tap, a right-click and a long press are each reported as '
      'themselves only', (tester) async {
    final pressable = Pressables();
    await showPressables(tester, [pressable('track')]);

    await tester.tap(named('track'));
    expect(pressable.reports, ['track: tap']);

    await rightClick(tester, 'track');
    expect(pressable.reports, ['track: tap', 'track: right-click']);

    pressable.reports.clear();
    final finger = await tester.startGesture(targetOf(tester, 'track').center);
    await tester.pump(kLongPressTimeout + kPressTimeout);
    expect(pressable.reports, ['track: long press']);

    await tester.pump(kLongPressTimeout * 2);
    await finger.up();
    await tester.pump();
    expect(pressable.reports, ['track: long press']);
  });

  testWidgets('without a menu a long press is a tap and a right-click is '
      'nothing', (tester) async {
    final pressable = Pressables();
    await showPressables(tester, [pressable('play', hasMenu: false)]);

    await tester.longPress(named('play'));
    expect(pressable.reports, ['play: tap']);

    await rightClick(tester, 'play');
    expect(pressable.reports, ['play: tap']);
  });
}

void _abandonedPressTests() {
  testWidgets('a press that slides off is no longer drawn and reports '
      'nothing', (tester) async {
    final pressable = Pressables();
    await showPressables(tester, [pressable('play')]);

    final finger = await tester.startGesture(targetOf(tester, 'play').center);
    await tester.pump(kPressTimeout);
    expect(pressable.states['play'], {WidgetState.pressed});

    await finger.moveBy(const Offset(0, 100));
    await tester.pump();
    expect(pressable.states['play'], isEmpty);

    await tester.pump(kLongPressTimeout);
    await finger.up();
    await tester.pump();
    expect(pressable.reports, isEmpty);
  });

  for (final (:kind, :held) in [
    (kind: 'short', held: Duration.zero),
    (kind: 'long', held: kLongPressTimeout),
  ]) {
    testWidgets('a $kind press that slides over the edge on to a neighbour is '
        'reported by neither', (tester) async {
      final pressable = Pressables();
      await showPressables(tester, [pressable('left'), pressable('right')]);

      final finger = await tester.startGesture(
        targetOf(tester, 'left').centerRight - const Offset(2, 0),
      );
      await tester.pump(kPressTimeout);
      expect(pressable.states['left'], {WidgetState.pressed});

      await finger.moveBy(const Offset(14, 0));
      await tester.pump(held);
      expect(pressable.states, {
        'left': <WidgetState>{},
        'right': <WidgetState>{},
      });

      await finger.moveBy(const Offset(-14, 0));
      await finger.up();
      await tester.pump();
      expect(pressable.reports, isEmpty);
    });
  }

  for (final (:enabledAgain, :states) in [
    (enabledAgain: false, states: {WidgetState.disabled}),
    (enabledAgain: true, states: <WidgetState>{}),
  ]) {
    testWidgets('one disabled ${enabledAgain ? 'for a moment ' : ''}while it '
        'is pressed reports nothing', (tester) async {
      final pressable = Pressables();
      await showPressables(tester, [pressable('play')]);

      final finger = await tester.startGesture(targetOf(tester, 'play').center);
      await tester.pump(kPressTimeout);
      expect(pressable.states['play'], {WidgetState.pressed});

      await showPressables(tester, [pressable('play', enabled: false)]);
      if (enabledAgain) await showPressables(tester, [pressable('play')]);
      expect(pressable.states['play'], states);

      await tester.pump(kLongPressTimeout);
      await finger.up();
      await tester.pump();
      expect(pressable.reports, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('one enabled while a finger is on it does not report that '
      'press', (tester) async {
    final pressable = Pressables();
    await showPressables(tester, [pressable('play', enabled: false)]);
    final finger = await tester.startGesture(targetOf(tester, 'play').center);
    await tester.pump(kPressTimeout);

    await showPressables(tester, [pressable('play')]);
    await tester.pump(kLongPressTimeout);
    await finger.up();
    await tester.pump();
    expect(pressable.reports, isEmpty);

    await tester.tap(named('play'));
    expect(pressable.reports, ['play: tap']);
  });

  testWidgets('one taken away while it is pressed reports nothing and does '
      'not fail', (tester) async {
    final pressable = Pressables();
    await showPressables(tester, [pressable('close')]);
    final finger = await tester.startGesture(targetOf(tester, 'close').center);
    await tester.pump(kPressTimeout);
    expect(pressable.states['close'], {WidgetState.pressed});

    await showPressables(tester, []);
    await finger.up();
    await tester.pump(kLongPressTimeout);

    expect(tester.takeException(), isNull);
    expect(pressable.reports, isEmpty);
  });
}

void _targetTests() {
  testWidgets('a small drawing keeps its size in the middle of a target of '
      '48 pixels that is pressed up to its corners', (tester) async {
    final pressable = Pressables();
    await showPressables(tester, [
      pressable('close', drawing: const Size(20, 10)),
    ]);

    final target = targetOf(tester, 'close');
    expect(target.size, const Size(48, 48));
    expect(_drawing(tester, 'close').size, const Size(20, 10));
    expect(_drawing(tester, 'close').center, target.center);

    await tester.tapAt(target.topLeft + const Offset(1, 1));
    await tester.tapAt(target.bottomRight - const Offset(1, 1));
    expect(pressable.reports, ['close: tap', 'close: tap']);
  });

  testWidgets('a drawing fills the width its parent sets, and a large one is '
      'the target', (tester) async {
    final pressable = Pressables();
    await showPressables(tester, [
      SizedBox(
        width: 300,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [pressable('row')],
        ),
      ),
      pressable('cover', drawing: const Size(120, 60)),
    ]);

    expect(targetOf(tester, 'row').size, const Size(300, 48));
    expect(_drawing(tester, 'row').size, const Size(300, 20));
    expect(targetOf(tester, 'cover').size, const Size(120, 60));
    expect(_drawing(tester, 'cover'), targetOf(tester, 'cover'));
  });

  testWidgets('two small neighbours share no pixel, and each reports the '
      'presses on its side', (tester) async {
    final pressable = Pressables();
    await showPressables(tester, [pressable('left'), pressable('right')]);

    final (left, right) = (targetOf(tester, 'left'), targetOf(tester, 'right'));
    expect(left.size, const Size(48, 48));
    expect(right.size, const Size(48, 48));
    expect(left.right, lessThanOrEqualTo(right.left));

    await tester.tapAt(left.centerRight - const Offset(1, 0));
    await tester.tapAt(right.centerLeft + const Offset(1, 0));
    expect(pressable.reports, ['left: tap', 'right: tap']);
  });
}

void _mouseTests() {
  testWidgets('a mouse over it, also after a touch, is a hand and a hover, '
      'but not while it is disabled', (tester) async {
    final pressable = Pressables();
    await showPressables(tester, [pressable('play')]);
    await tester.tap(named('play'));
    await tester.pump();

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(10, 10));
    MouseCursor? cursor() =>
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1);
    void expectMouse(MouseCursor shape, Set<WidgetState> states) {
      expect(cursor(), shape);
      expect(pressable.states['play'], states);
    }

    await tester.pump();
    expectMouse(SystemMouseCursors.basic, {});

    // The corner of the target, outside the drawing.
    await mouse.moveTo(targetOf(tester, 'play').topLeft + const Offset(1, 1));
    await tester.pump();
    expectMouse(SystemMouseCursors.click, {WidgetState.hovered});

    await showPressables(tester, [pressable('play', enabled: false)]);
    await tester.pump();
    expectMouse(SystemMouseCursors.basic, {WidgetState.disabled});

    await showPressables(tester, [pressable('play')]);
    await tester.pump();
    expectMouse(SystemMouseCursors.click, {WidgetState.hovered});

    await mouse.moveTo(const Offset(10, 10));
    await tester.pump();
    expectMouse(SystemMouseCursors.basic, {});
  });
}

void _disabledTests() {
  testWidgets('a disabled one is passed over by the keyboard and reports '
      'nothing', (tester) async {
    final pressable = Pressables();
    await showPressables(tester, [
      pressable('first'),
      pressable('off', enabled: false),
      pressable('last'),
    ]);
    expect(pressable.states['off'], {WidgetState.disabled});

    await tester.tap(named('off'));
    await tester.longPress(named('off'));
    await rightClick(tester, 'off');
    expect(pressable.reports, isEmpty);

    for (var i = 0; i < 2; i++) {
      await pressKey(tester, LogicalKeyboardKey.tab);
      await pressKey(tester, LogicalKeyboardKey.enter);
    }
    expect(pressable.reports, ['first: tap', 'last: tap']);
  });

  testWidgets('one that is disabled while the keyboard is on it loses the '
      'focus', (tester) async {
    final pressable = Pressables();
    await showPressables(tester, [pressable('play')]);
    await pressKey(tester, LogicalKeyboardKey.tab);
    expect(pressable.states['play'], {WidgetState.focused});

    await showPressables(tester, [pressable('play', enabled: false)]);
    await pressKey(tester, LogicalKeyboardKey.enter);
    await pressKey(tester, LogicalKeyboardKey.contextMenu);

    expect(pressable.states['play'], {WidgetState.disabled});
    expect(await boundsOf(tester, OsmlTokens.dark.color(.firstInk)), isNull);
    expect(pressable.reports, isEmpty);
  });
}

void _screenReaderTests() {
  testWidgets('a screen reader taps and long-presses the whole target, and '
      'finds nothing to press on a disabled one', (tester) async {
    final pressable = Pressables();
    await showPressables(tester, [pressable('track')]);
    final presses = find.semantics.byAnyAction(const [
      SemanticsAction.tap,
      SemanticsAction.longPress,
    ]);
    expect(presses.evaluate().single.rect.size, const Size(48, 48));

    tester.semantics.tap(presses);
    tester.semantics.longPress(presses);
    expect(pressable.reports, ['track: tap', 'track: long press']);

    await showPressables(tester, [pressable('track', enabled: false)]);
    expect(presses.evaluate(), isEmpty);
  });
}
