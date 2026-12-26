import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/slider.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../../helpers/painted_parts.dart';
import '../../../helpers/pressables.dart' show pressKey;
import '../../../helpers/typed_parts.dart';
import 'player_stage.dart';
import 'volume_stage.dart';

/// When the volume control opens and closes, and what it sets.
void main() {
  setUpAll(loadAppFonts);

  _pointerTests();
  _pressElsewhereTests();
  _phoneTests();
  _keyboardTests();
  _escapeTests();
  _setTests();
  _spokenTests();
  _repaintTests();
  _roomTests();
}

void _pointerTests() {
  testWidgets(
    'on wide the strip opens under the pointer, stays while that goes '
    'straight from the sign to the minus, and closes behind it',
    (tester) async {
      final player = await showVolume(tester, width: wideWidth);
      final sign = tester.getCenter(volumeSign);
      final mouse = await mouseAt(tester, sign);
      addTearDown(mouse.removePointer);
      await tester.pump();
      expect(volumeStrip, findsOneWidget);

      final minus = tester.getCenter(stripButton('Volume down'));
      for (var step = 1; step <= 20; step++) {
        await mouse.moveTo(Offset.lerp(sign, minus, step / 20)!);
        await tester.pump();
        expect(volumeStrip, findsOneWidget, reason: 'step $step');
      }

      // Beside the straight way, over the button of the next track.
      await mouse.moveTo(tester.getCenter(playerButton('Next track')));
      await tester.pump();
      expect(volumeStrip, findsNothing);
      expect(player.calls, isEmpty);
    },
  );

  testWidgets('on wide a strip that was pressed stays when the pointer leaves, '
      'also in the middle of a drag', (tester) async {
    final player = await showVolume(tester, width: wideWidth);
    final mouse = await mouseAt(tester, tester.getCenter(volumeSign));
    addTearDown(mouse.removePointer);
    await tester.pump();

    final line = tester.getRect(find.byType(Slider));
    await mouse.moveTo(line.center);
    await mouse.down(line.center);
    await mouse.moveTo(line.center + const Offset(20, 0));
    await tester.pump();
    await mouse.moveTo(Offset(line.left - 200, 700));
    await tester.pump();
    expect(volumeStrip, findsOneWidget);
    expect(player.calls.last, 'volume 0.0');

    await mouse.up();
    await tester.pump();
    expect(volumeStrip, findsOneWidget);
  });

  testWidgets(
    'on wide a click on the sign under the mouse keeps the strip open '
    'when the mouse leaves, and a second click closes it',
    (tester) async {
      await showVolume(tester, width: wideWidth);
      final sign = tester.getCenter(volumeSign);
      final mouse = await mouseAt(tester, sign);
      addTearDown(mouse.removePointer);
      Future<void> click() async {
        await mouse.down(sign);
        await mouse.up();
        await tester.pump();
      }

      await tester.pump();
      await click();
      await mouse.moveTo(tester.getCenter(playerButton('Next track')));
      await tester.pump();
      expect(volumeStrip, findsOneWidget);

      await mouse.moveTo(sign);
      await tester.pump();
      await click();
      expect(volumeStrip, findsNothing);
    },
  );
}

void _pressElsewhereTests() {
  for (final (width, below) in [
    (wideWidth, playerButton('Next track')),
    (phoneWidth, find.byKey(VolumePlace.below)),
  ]) {
    testWidgets('at ${width.round()} px a press elsewhere closes the strip and '
        'still does what it is for, once', (tester) async {
      var taps = 0;
      final player = await showVolume(
        tester,
        width: width,
        onTapBelow: () => taps++,
      );
      await tester.tap(volumeSign);
      await tester.pump();
      expect(volumeStrip, findsOneWidget);

      await tester.tap(below);
      await tester.pump();
      expect(volumeStrip, findsNothing);
      expect(taps + player.calls.where((call) => call == 'next').length, 1);
    });
  }
}

void _phoneTests() {
  testWidgets('on the phone a tap on the sign puts the strip between the '
      'controls and what follows, and a second one takes it away', (
    tester,
  ) async {
    await showVolume(tester, width: phoneWidth);
    double topBelow() => tester.getTopLeft(find.byKey(VolumePlace.below)).dy;
    final closed = topBelow();

    await tester.tap(volumeSign);
    await tester.pump();
    expect(topBelow() - closed, 52);
    expect(tester.getRect(volumeStrip).bottom, lessThan(topBelow()));

    // A press on the strip itself, beside its buttons.
    await tester.tapAt(tester.getTopLeft(volumeStrip) + const Offset(8, 20));
    await tester.pump();
    expect(volumeStrip, findsOneWidget);

    await tester.tap(volumeSign);
    await tester.pump();
    expect(volumeStrip, findsNothing);
    expect(topBelow(), closed);
  });

  testWidgets('on the phone the focus alone does not open the strip, and Enter '
      'does', (tester) async {
    await showVolume(tester, width: phoneWidth);
    await _focusSign(tester);
    expect(volumeStrip, findsNothing);

    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(volumeStrip, findsOneWidget);
  });
}

/// Moves the focus to the sign, the sixth of the buttons.
Future<void> _focusSign(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await pressKey(tester, LogicalKeyboardKey.tab);
  }
  final focused = FocusManager.instance.primaryFocus!.context!;
  expect(
    find.ancestor(of: find.byWidget(focused.widget), matching: volumeSign),
    findsOneWidget,
  );
}

Future<void> _typeSign(WidgetTester tester, String character) async {
  final key = character == '+'
      ? LogicalKeyboardKey.numpadAdd
      : LogicalKeyboardKey.minus;
  await tester.sendKeyEvent(key, character: character);
  await tester.pump();
}

void _keyboardTests() {
  testWidgets('on wide the strip opens with the focus on the sign, each key '
      'moves the volume by 5 points and stops at the ends, and the strip '
      'closes as the focus leaves', (tester) async {
    final player = await showVolume(tester, width: wideWidth, volume: 0.88);
    await _focusSign(tester);
    expect(volumeStrip, findsOneWidget);

    await pressKey(tester, LogicalKeyboardKey.arrowUp);
    await _typeSign(tester, '+');
    await pressKey(tester, LogicalKeyboardKey.arrowRight);
    await pressKey(tester, LogicalKeyboardKey.arrowRight);
    expect(player.calls, ['volume 0.93', 'volume 0.98', 'volume 1.0']);

    player.calls.clear();
    await pressKey(tester, LogicalKeyboardKey.arrowDown);
    await _typeSign(tester, '-');
    await pressKey(tester, LogicalKeyboardKey.arrowLeft);
    expect(player.calls, ['volume 0.95', 'volume 0.9', 'volume 0.85']);

    await pressKey(tester, LogicalKeyboardKey.tab);
    expect(volumeStrip, findsNothing);
  });

  testWidgets('the arrow keys stop at 0', (tester) async {
    final player = await showVolume(tester, width: wideWidth, volume: 0.07);
    await _focusSign(tester);
    for (var i = 0; i < 4; i++) {
      await pressKey(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(player.calls, ['volume 0.02', 'volume 0.0']);
  });
}

void _escapeTests() {
  testWidgets('Escape closes the strip and goes no further, wherever the focus '
      'is, and only while the strip is open', (tester) async {
    var escapes = 0;
    KeyEventResult count(FocusNode _, KeyEvent event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.escape) {
        escapes++;
      }
      return KeyEventResult.ignored;
    }

    final root = FocusManager.instance.rootScope;
    root.onKeyEvent = count;
    addTearDown(() => root.onKeyEvent = null);

    final player = await showVolume(tester, width: wideWidth);
    final mouse = await mouseAt(tester, tester.getCenter(volumeSign));
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(volumeStrip, findsOneWidget);
    await pressKey(tester, LogicalKeyboardKey.escape);
    expect(volumeStrip, findsNothing);
    expect(escapes, 0);

    await _focusSign(tester);
    expect(volumeStrip, findsOneWidget);
    await pressKey(tester, LogicalKeyboardKey.escape);
    expect(volumeStrip, findsNothing);
    expect(escapes, 0);

    await pressKey(tester, LogicalKeyboardKey.arrowUp);
    expect(player.calls, isEmpty);
    await pressKey(tester, LogicalKeyboardKey.escape);
    expect(escapes, 1);
  });

  testWidgets('Escape closes a dialog over the player before the strip', (
    tester,
  ) async {
    await showVolume(tester, width: wideWidth);
    await tester.tap(volumeSign);
    await tester.pump();
    final dialog = RawDialogRoute<void>(
      barrierLabel: 'Close',
      transitionDuration: Duration.zero,
      pageBuilder: (_, _, _) =>
          const Focus(autofocus: true, child: SizedBox.expand()),
    );
    unawaited(Navigator.of(tester.element(volumeSign)).push(dialog));
    await tester.pumpAndSettle();
    expect(dialog.isCurrent, isTrue);

    await pressKey(tester, LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(dialog.isActive, isFalse);
    expect(volumeStrip, findsOneWidget);

    await pressKey(tester, LogicalKeyboardKey.escape);
    expect(volumeStrip, findsNothing);
  });

  testWidgets('Escape does nothing once the player has gone with its strip '
      'open', (tester) async {
    await showVolume(tester, width: phoneWidth);
    await tester.tap(volumeSign);
    await tester.pump();
    expect(volumeStrip, findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await pressKey(tester, LogicalKeyboardKey.escape);
    expect(tester.takeException(), isNull);
  });
}

void _setTests() {
  testWidgets('minus and plus move the volume by 5 points and stop at 0 and '
      '100', (tester) async {
    final player = await showVolume(tester, width: phoneWidth, volume: 0.93);
    await tester.tap(volumeSign);
    await tester.pump();
    Future<void> press(String label, int times) async {
      for (var i = 0; i < times; i++) {
        await tester.tap(stripButton(label));
        await tester.pump();
      }
    }

    await press('Volume up', 3);
    expect(player.calls, ['volume 0.98', 'volume 1.0']);
    await press('Volume down', 21);
    expect(player.calls, hasLength(2 + 20));
    expect(player.calls[2], 'volume 0.95');
    expect(player.calls.last, 'volume 0.0');
  });

  testWidgets(
    'a drag sets the volume on the way, in whole percent, and one that '
    'the system takes away puts it back',
    (tester) async {
      final player = await showVolume(tester, width: phoneWidth, volume: 0.4);
      await tester.tap(volumeSign);
      await tester.pump();
      final line = tester.getRect(find.byType(Slider));
      Offset at(double part) =>
          Offset(line.left + part * line.width, line.center.dy);

      final finger = await tester.startGesture(at(0.4));
      await finger.moveTo(at(0.5));
      await tester.pump();
      await finger.moveTo(at(0.634));
      await tester.pump();
      expect(player.calls.last, 'volume 0.63');
      expect(typedIn(tester, volumeStrip), contains('63%'));

      await finger.cancel();
      await tester.pump();
      expect(player.calls.last, 'volume 0.4');
    },
  );
}

void _spokenTests() {
  testWidgets('a screen reader hears the percent on the sign, whether that is '
      'open, and the percent on the slider', (tester) async {
    await showVolume(tester, width: phoneWidth, volume: 0.43);
    Matcher signThatIs({required bool open}) => isSemantics(
      isButton: true,
      hasTapAction: true,
      value: '43%',
      hasExpandedState: true,
      isExpanded: open,
      hasToggledState: false,
    );
    expect(tester.getSemantics(volumeSign), signThatIs(open: false));

    await tester.tap(volumeSign);
    await tester.pump();
    expect(tester.getSemantics(volumeSign), signThatIs(open: true));
    expect(
      tester.getSemantics(find.byType(Slider)),
      isSemantics(
        label: 'Volume',
        isSlider: true,
        value: '43%',
        increasedValue: '48%',
        decreasedValue: '38%',
      ),
    );
  });
}

void _repaintTests() {
  for (final width in [phoneWidth, wideWidth]) {
    testWidgets(
      'at ${width.round()} px a drag has nothing but the strip painted '
      'again',
      (tester) async {
        final player = await showVolume(tester, width: width);
        await tester.tap(volumeSign);
        await tester.pump();
        final line = tester.getRect(find.byType(Slider));
        final finger = await tester.startGesture(line.center);
        await finger.moveBy(const Offset(30, 0));
        await tester.pump();
        player.calls.clear();

        final painted = await partsPaintedDuring(() async {
          await finger.moveBy(const Offset(30, 0));
          await tester.pump();
        });
        expect(player.calls, hasLength(1));
        final strip = tester.renderObject(volumeStrip);
        // The rest has no ink, such as the percent of the sign, which is
        // spoken.
        final inked = painted.where(
          (part) =>
              part is RenderCustomPaint ||
              part is RenderParagraph ||
              part is RenderDecoratedBox,
        );
        expect(inked, isNotEmpty);
        expect(inked.where((part) => !isWithin(part, strip)), isEmpty);
        await finger.up();
      },
    );
  }
}

void _roomTests() {
  testWidgets('the open strip holds on the narrowest phone with the largest '
      'text, with room for the slider', (tester) async {
    setTextScale(tester, 2);
    await showVolume(tester, width: 320, volume: 1);
    await tester.tap(volumeSign);
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(Slider)).width, greaterThan(100));
  });
}
