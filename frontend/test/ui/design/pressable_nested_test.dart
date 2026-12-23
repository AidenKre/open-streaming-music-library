import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/pressables.dart';

/// A row with [inside] in its middle.
Widget _row(Pressables pressable, Widget inside) =>
    pressable('row', drawing: const Size(300, 100), inside: inside);

/// Shows a row that has a menu, with a button in its middle.
Future<void> _showRowWithButton(
  WidgetTester tester,
  Pressables pressable, {
  bool enabled = true,
  bool hasMenu = false,
}) => showPressables(tester, [
  _row(pressable, pressable('button', enabled: enabled, hasMenu: hasMenu)),
]);

void main() {
  _pointerTests();
  _disabledTests();
  _keyboardTests();
  _screenReaderTests();
}

void _pointerTests() {
  testWidgets('a pointer on a button in a row is reported by the button, and '
      'by the row what the button has no callback for', (tester) async {
    final pressable = Pressables();
    await _showRowWithButton(tester, pressable);

    await tester.tap(named('button'));
    await rightClick(tester, 'button');
    expect(pressable.reports, ['button: tap', 'row: right-click']);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: targetOf(tester, 'button').center);
    await tester.pump();
    expect(pressable.states, {
      'row': {WidgetState.hovered},
      'button': {WidgetState.hovered},
    });
  });
}

void _disabledTests() {
  testWidgets('a tap on a disabled button in a row is no press on the '
      'row', (tester) async {
    final pressable = Pressables();
    await _showRowWithButton(tester, pressable, enabled: false);
    final states = {
      'row': <WidgetState>{},
      'button': {WidgetState.disabled},
    };

    final finger = await tester.startGesture(targetOf(tester, 'button').center);
    await tester.pump(kPressTimeout);
    expect(pressable.states, states);
    await finger.up();
    await tester.pump();
    expect(pressable.states, states);
    expect(pressable.reports, isEmpty);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: targetOf(tester, 'button').center);
    await tester.pump();
    expect(
      RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
      SystemMouseCursors.basic,
    );
  });

  for (final enabled in [true, false]) {
    testWidgets('a menu asked for on ${enabled ? 'an enabled' : 'a disabled'} '
        'button is the one of the row only when the button has none', (
      tester,
    ) async {
      final pressable = Pressables();
      await _showRowWithButton(tester, pressable, enabled: enabled);
      await tester.longPress(named('button'));
      await rightClick(tester, 'button');
      expect(pressable.reports, ['row: long press', 'row: right-click']);

      pressable.reports.clear();
      await _showRowWithButton(
        tester,
        pressable,
        enabled: enabled,
        hasMenu: true,
      );
      await tester.longPress(named('button'));
      await rightClick(tester, 'button');
      expect(pressable.reports, [
        if (enabled) ...['button: long press', 'button: right-click'],
      ]);
    });
  }

  for (final (:kind, :hasMenu, :held) in [
    (kind: 'short', hasMenu: false, held: Duration.zero),
    (kind: 'long', hasMenu: true, held: kLongPressTimeout),
  ]) {
    testWidgets('a $kind press on a button in a row is never one on the row, '
        'also when the button is disabled during it', (tester) async {
      final pressable = Pressables();
      await _showRowWithButton(tester, pressable, hasMenu: hasMenu);

      final finger = await tester.startGesture(
        targetOf(tester, 'button').center,
      );
      await tester.pump(kPressTimeout);
      expect(pressable.states, {
        'row': <WidgetState>{},
        'button': {WidgetState.pressed},
      });

      await _showRowWithButton(
        tester,
        pressable,
        enabled: false,
        hasMenu: hasMenu,
      );
      await tester.pump(held);
      await finger.up();
      await tester.pump();
      expect(pressable.reports, isEmpty);
    });
  }
}

void _keyboardTests() {
  testWidgets('with the keyboard on a button in a row both are focused, and '
      'the ring is around the button', (tester) async {
    final pressable = Pressables();
    await _showRowWithButton(tester, pressable);
    await pressKey(tester, LogicalKeyboardKey.tab);
    expect(pressable.states['button'], isEmpty);
    expect(pressable.states['row'], {WidgetState.focused});

    await pressKey(tester, LogicalKeyboardKey.tab);
    expect(pressable.states, {
      'row': {WidgetState.focused},
      'button': {WidgetState.focused},
    });
    expect(
      await boundsOf(tester, OsmlTokens.dark.color(.firstInk)),
      targetOf(tester, 'button'),
    );

    await pressKey(tester, LogicalKeyboardKey.enter);
    await pressShiftF10(tester);
    expect(pressable.reports, ['button: tap', 'row: right-click']);
  });

  testWidgets('Enter and Space in another part of a row do not tap the '
      'row', (tester) async {
    final pressable = Pressables();
    final part = UniqueKey();
    await showPressables(tester, [
      _row(
        pressable,
        Focus(
          key: part,
          autofocus: true,
          child: const SizedBox.square(dimension: 20),
        ),
      ),
    ]);

    await pressKey(tester, LogicalKeyboardKey.enter);
    await pressKey(tester, LogicalKeyboardKey.space);
    expect(pressable.reports, isEmpty);

    Focus.of(tester.element(find.byKey(part))).requestFocus();
    await tester.pump();
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(pressable.reports, ['row: tap']);
  });
}

void _screenReaderTests() {
  testWidgets('a screen reader finds a disabled button in a row on its own, as '
      'disabled and with nothing to press', (tester) async {
    final pressable = Pressables();
    await _showRowWithButton(tester, pressable, enabled: false);

    final button = tester.getSemantics(named('drawing of button'));
    final data = button.getSemanticsData();
    expect(button.rect.size, const Size(48, 48));
    expect(data.hasAction(SemanticsAction.tap), isFalse);
    expect(data.flagsCollection.isEnabled, Tristate.isFalse);
  });
}
