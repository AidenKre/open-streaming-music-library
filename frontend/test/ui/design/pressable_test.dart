import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/pressable.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/osml_themes.dart';
import '../../helpers/pump_app.dart';

/// Pressables by name, all that they reported, in order, and the states each
/// was last drawn in.
class _Pressables {
  final reports = <String>[];
  final states = <String, Set<WidgetState>>{};

  /// One without a menu has only the callback for a tap.
  Widget call(
    String name, {
    bool enabled = true,
    bool hasMenu = true,
    Size drawing = const Size.square(20),
    Widget? inside,
  }) => Pressable(
    key: ValueKey(name),
    enabled: enabled,
    onTap: () => reports.add('$name: tap'),
    onLongPress: hasMenu ? () => reports.add('$name: long press') : null,
    onRightClick: hasMenu ? () => reports.add('$name: right-click') : null,
    builder: (_, states) {
      this.states[name] = {...states};
      return SizedBox.fromSize(
        key: ValueKey('drawing of $name'),
        size: drawing,
        child: inside == null ? null : Center(child: inside),
      );
    },
  );
}

Finder _named(String name) => find.byKey(ValueKey(name));

Rect _target(WidgetTester tester, String name) => tester.getRect(_named(name));

Rect _drawing(WidgetTester tester, String name) =>
    tester.getRect(_named('drawing of $name'));

final _screen = GlobalKey();

/// Shows [children] in a line in the middle of the screen, or puts them in
/// the place of the ones shown before.
Future<void> _show(
  WidgetTester tester,
  List<Widget> children, {
  OsmlTokens tokens = OsmlTokens.dark,
}) async {
  await pumpApp(
    tester,
    RepaintBoundary(
      key: _screen,
      child: OsmlTheme(
        tokens: tokens,
        child: Center(
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _pressKey(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pump();
}

Future<void> _pressShiftF10(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.f10);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.pump();
}

Future<void> _rightClick(WidgetTester tester, String name) async {
  final mouse = await tester.startGesture(
    _target(tester, name).center,
    buttons: kSecondaryButton,
    kind: PointerDeviceKind.mouse,
  );
  await mouse.up();
  await mouse.removePointer();
  await tester.pump();
}

/// The smallest rectangle around every pixel of the screen in [color], null
/// when there is none.
Future<Rect?> _boundsOf(WidgetTester tester, Color color) async {
  final screen =
      _screen.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final (pixels, width) = (await tester.runAsync(() async {
    final image = await screen.toImage();
    final data = await image.toByteData();
    final result = (data!.buffer.asUint32List(), image.width);
    image.dispose();
    return result;
  }))!;
  final wanted = _pixelOf(color);

  Rect? bounds;
  for (final (index, pixel) in pixels.indexed) {
    if (pixel != wanted) continue;
    final at = Offset((index % width).toDouble(), (index ~/ width).toDouble());
    final square = at & const Size.square(1);
    bounds = bounds?.expandToInclude(square) ?? square;
  }
  return bounds;
}

/// [color] as [ui.ImageByteFormat.rawRgba] has it, read as one number.
int _pixelOf(Color color) {
  final argb = color.toARGB32();
  final bytes = Uint8List.fromList([
    argb >> 16 & 0xFF,
    argb >> 8 & 0xFF,
    argb & 0xFF,
    argb >> 24 & 0xFF,
  ]);
  return bytes.buffer.asUint32List().single;
}

void main() {
  _keyboardTests();
  _ringTests();
  _pressTests();
  _abandonedPressTests();
  _targetTests();
  _mouseTests();
  _disabledTests();
  _nestedTests();
  _screenReaderTests();
}

void _keyboardTests() {
  testWidgets('Enter and Space each report one tap, also when the key is '
      'held', (tester) async {
    final pressable = _Pressables();
    await _show(tester, [pressable('play')]);
    await _pressKey(tester, LogicalKeyboardKey.tab);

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
    final pressable = _Pressables();
    await _show(tester, [pressable('album')]);
    await _pressKey(tester, LogicalKeyboardKey.tab);

    await _pressKey(tester, LogicalKeyboardKey.contextMenu);
    expect(pressable.reports, ['album: right-click']);

    await _pressKey(tester, LogicalKeyboardKey.f10);
    expect(pressable.reports, ['album: right-click']);

    await _pressShiftF10(tester);
    expect(pressable.reports, ['album: right-click', 'album: right-click']);
  });
}

void _ringTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('in the $theme theme a ring runs along the edge of the target '
        'the keyboard is on, until a touch', (tester) async {
      final ink = tokens.color(.firstInk);
      final pressable = _Pressables();
      await _show(tester, tokens: tokens, [
        pressable('first'),
        pressable('second'),
      ]);
      final second = _target(tester, 'second');
      expect(await _boundsOf(tester, ink), isNull);

      await _pressKey(tester, LogicalKeyboardKey.tab);
      expect(await _boundsOf(tester, ink), _target(tester, 'first'));

      await _pressKey(tester, LogicalKeyboardKey.tab);
      expect(await _boundsOf(tester, ink), second);
      expect(_target(tester, 'second'), second);
      expect(pressable.states, {
        'first': <WidgetState>{},
        'second': {WidgetState.focused},
      });

      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      expect(await _boundsOf(tester, ink), isNull);
      expect(pressable.states['second'], isEmpty);
    });
  }
}

void _pressTests() {
  testWidgets('a tap, a right-click and a long press are each reported as '
      'themselves only', (tester) async {
    final pressable = _Pressables();
    await _show(tester, [pressable('track')]);

    await tester.tap(_named('track'));
    expect(pressable.reports, ['track: tap']);

    await _rightClick(tester, 'track');
    expect(pressable.reports, ['track: tap', 'track: right-click']);

    pressable.reports.clear();
    final finger = await tester.startGesture(_target(tester, 'track').center);
    await tester.pump(kLongPressTimeout + kPressTimeout);
    expect(pressable.reports, ['track: long press']);

    await tester.pump(kLongPressTimeout * 2);
    await finger.up();
    await tester.pump();
    expect(pressable.reports, ['track: long press']);
  });

  testWidgets('without a menu a long press is a tap and a right-click is '
      'nothing', (tester) async {
    final pressable = _Pressables();
    await _show(tester, [pressable('play', hasMenu: false)]);

    await tester.longPress(_named('play'));
    expect(pressable.reports, ['play: tap']);

    await _rightClick(tester, 'play');
    expect(pressable.reports, ['play: tap']);
  });
}

void _abandonedPressTests() {
  testWidgets('a press that slides off is no longer drawn and reports '
      'nothing', (tester) async {
    final pressable = _Pressables();
    await _show(tester, [pressable('play')]);

    final finger = await tester.startGesture(_target(tester, 'play').center);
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

  for (final (:enabledAgain, :states) in [
    (enabledAgain: false, states: {WidgetState.disabled}),
    (enabledAgain: true, states: <WidgetState>{}),
  ]) {
    testWidgets('one disabled ${enabledAgain ? 'for a moment ' : ''}while it '
        'is pressed reports nothing', (tester) async {
      final pressable = _Pressables();
      await _show(tester, [pressable('play')]);

      final finger = await tester.startGesture(_target(tester, 'play').center);
      await tester.pump(kPressTimeout);
      expect(pressable.states['play'], {WidgetState.pressed});

      await _show(tester, [pressable('play', enabled: false)]);
      if (enabledAgain) await _show(tester, [pressable('play')]);
      expect(pressable.states['play'], states);

      await tester.pump(kLongPressTimeout);
      await finger.up();
      await tester.pump();
      expect(pressable.reports, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('one taken away while it is pressed reports nothing and does '
      'not fail', (tester) async {
    final pressable = _Pressables();
    await _show(tester, [pressable('close')]);
    final finger = await tester.startGesture(_target(tester, 'close').center);
    await tester.pump(kPressTimeout);
    expect(pressable.states['close'], {WidgetState.pressed});

    await _show(tester, []);
    await finger.up();
    await tester.pump(kLongPressTimeout);

    expect(tester.takeException(), isNull);
    expect(pressable.reports, isEmpty);
  });
}

void _targetTests() {
  testWidgets('a small drawing keeps its size in the middle of a target of '
      '48 pixels that is pressed up to its corners', (tester) async {
    final pressable = _Pressables();
    await _show(tester, [pressable('close', drawing: const Size(20, 10))]);

    final target = _target(tester, 'close');
    expect(target.size, const Size(48, 48));
    expect(_drawing(tester, 'close').size, const Size(20, 10));
    expect(_drawing(tester, 'close').center, target.center);

    await tester.tapAt(target.topLeft + const Offset(1, 1));
    await tester.tapAt(target.bottomRight - const Offset(1, 1));
    expect(pressable.reports, ['close: tap', 'close: tap']);
  });

  testWidgets('a drawing fills the width its parent sets, and a large one is '
      'the target', (tester) async {
    final pressable = _Pressables();
    await _show(tester, [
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

    expect(_target(tester, 'row').size, const Size(300, 48));
    expect(_drawing(tester, 'row').size, const Size(300, 20));
    expect(_target(tester, 'cover').size, const Size(120, 60));
    expect(_drawing(tester, 'cover'), _target(tester, 'cover'));
  });

  testWidgets('two small neighbours share no pixel, and each reports the '
      'presses on its side', (tester) async {
    final pressable = _Pressables();
    await _show(tester, [pressable('left'), pressable('right')]);

    final (left, right) = (_target(tester, 'left'), _target(tester, 'right'));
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
    final pressable = _Pressables();
    await _show(tester, [pressable('play')]);
    await tester.tap(_named('play'));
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
    await mouse.moveTo(_target(tester, 'play').topLeft + const Offset(1, 1));
    await tester.pump();
    expectMouse(SystemMouseCursors.click, {WidgetState.hovered});

    await _show(tester, [pressable('play', enabled: false)]);
    await tester.pump();
    expectMouse(SystemMouseCursors.basic, {WidgetState.disabled});

    await _show(tester, [pressable('play')]);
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
    final pressable = _Pressables();
    await _show(tester, [
      pressable('first'),
      pressable('off', enabled: false),
      pressable('last'),
    ]);
    expect(pressable.states['off'], {WidgetState.disabled});

    await tester.tap(_named('off'));
    await tester.longPress(_named('off'));
    await _rightClick(tester, 'off');
    expect(pressable.reports, isEmpty);

    for (var i = 0; i < 2; i++) {
      await _pressKey(tester, LogicalKeyboardKey.tab);
      await _pressKey(tester, LogicalKeyboardKey.enter);
    }
    expect(pressable.reports, ['first: tap', 'last: tap']);
  });

  testWidgets('one that is disabled while the keyboard is on it loses the '
      'focus', (tester) async {
    final pressable = _Pressables();
    await _show(tester, [pressable('play')]);
    await _pressKey(tester, LogicalKeyboardKey.tab);
    expect(pressable.states['play'], {WidgetState.focused});

    await _show(tester, [pressable('play', enabled: false)]);
    await _pressKey(tester, LogicalKeyboardKey.enter);
    await _pressKey(tester, LogicalKeyboardKey.contextMenu);

    expect(pressable.states['play'], {WidgetState.disabled});
    expect(await _boundsOf(tester, OsmlTokens.dark.color(.firstInk)), isNull);
    expect(pressable.reports, isEmpty);
  });
}

void _nestedTests() {
  Widget rowWithButton(_Pressables pressable) => pressable(
    'row',
    drawing: const Size(300, 100),
    inside: pressable('button', hasMenu: false),
  );

  testWidgets('a pointer on a button in a row is reported by the button, and '
      'by the row what the button has no callback for', (tester) async {
    final pressable = _Pressables();
    await _show(tester, [rowWithButton(pressable)]);

    await tester.tap(_named('button'));
    await _rightClick(tester, 'button');
    expect(pressable.reports, ['button: tap', 'row: right-click']);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: _target(tester, 'button').center);
    await tester.pump();
    expect(pressable.states, {
      'row': {WidgetState.hovered},
      'button': {WidgetState.hovered},
    });
  });

  testWidgets('with the keyboard on a button in a row both are focused, and '
      'the ring is around the button', (tester) async {
    final pressable = _Pressables();
    await _show(tester, [rowWithButton(pressable)]);
    await _pressKey(tester, LogicalKeyboardKey.tab);
    expect(pressable.states['button'], isEmpty);
    expect(pressable.states['row'], {WidgetState.focused});

    await _pressKey(tester, LogicalKeyboardKey.tab);
    expect(pressable.states, {
      'row': {WidgetState.focused},
      'button': {WidgetState.focused},
    });
    expect(
      await _boundsOf(tester, OsmlTokens.dark.color(.firstInk)),
      _target(tester, 'button'),
    );

    await _pressKey(tester, LogicalKeyboardKey.enter);
    await _pressShiftF10(tester);
    expect(pressable.reports, ['button: tap', 'row: right-click']);
  });
}

void _screenReaderTests() {
  testWidgets('a screen reader taps and long-presses the whole target, and '
      'finds nothing to press on a disabled one', (tester) async {
    final pressable = _Pressables();
    await _show(tester, [pressable('track')]);
    final presses = find.semantics.byAnyAction(const [
      SemanticsAction.tap,
      SemanticsAction.longPress,
    ]);
    expect(presses.evaluate().single.rect.size, const Size(48, 48));

    tester.semantics.tap(presses);
    tester.semantics.longPress(presses);
    expect(pressable.reports, ['track: tap', 'track: long press']);

    await _show(tester, [pressable('track', enabled: false)]);
    expect(presses.evaluate(), isEmpty);
  });
}
