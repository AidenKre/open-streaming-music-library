import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/line_look.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/pump_app.dart';
import 'slider_rig.dart';

/// A place on the line, to a pixel and a half of its 200.
Matcher _around(double part) => closeTo(part, 0.0075);

/// Whether anything on the screen has the colour [ink].
Future<bool> _shows(WidgetTester tester, OsmlColor ink) async =>
    await boundsOf(tester, OsmlTokens.dark.color(ink)) != null;

void main() {
  setUpAll(loadAppFonts);

  _dragTests();
  _pressTests();
  _abandonedDragTests();
  _keyboardTests();
  _focusTests();
  _lookTests();
  _screenReaderTests();
  _disabledTests();
}

void _dragTests() {
  testWidgets('a drag reports the values on the way and the last one once, '
      'when it is let go', (tester) async {
    final rig = SliderRig(tester);
    await rig.show();

    final finger = await rig.dragTo(0.25);
    expect(rig.reports.last, 'changing 0.25');
    expect(await rig.handle(), _around(0.25));

    await finger.moveTo(rig.at(0.75));
    await tester.pump();
    expect(rig.reports.last, 'changing 0.75');
    expect(rig.ends, isEmpty);

    await finger.up();
    await tester.pump();
    expect(rig.reports.last, 'changed 0.75');
    expect(rig.ends, ['changed 0.75']);
    expect(await rig.handle(), _around(0.5));
  });

  testWidgets('a value from outside, also an unknown one, does not move the '
      'handle while it is dragged', (tester) async {
    final rig = SliderRig(tester);
    await rig.show();
    final finger = await rig.dragTo(0.25);

    for (final value in [0.9, null]) {
      await rig.show(value: value);
      expect(await rig.handle(), _around(0.25), reason: '$value');
    }
    expect(spokenAs('Position').value, '1:03 of 4:12');

    await finger.moveTo(rig.at(0.3));
    await finger.up();
    expect(rig.ends, ['changed 0.30']);

    await rig.show(value: 0.9);
    expect(await rig.handle(), _around(0.9));
  });

  testWidgets('a drag past an end stays at the end', (tester) async {
    final rig = SliderRig(tester);
    await rig.show();

    for (final part in [1.4, -0.4]) {
      final finger = await rig.dragTo(part);
      expect(await rig.handle(), _around(part > 0 ? 1 : 0));
      await finger.up();
      await tester.pump();
    }

    expect(rig.ends, ['changed 1.00', 'changed 0.00']);
  });
}

void _pressTests() {
  testWidgets('a tap on the line reports its place once', (tester) async {
    final rig = SliderRig(tester);
    await rig.show();

    await tester.tapAt(rig.at(0.25));
    await tester.pump();

    expect(rig.reports, ['changed 0.25']);
  });

  testWidgets('a finger that scrolls the page moves nothing', (tester) async {
    final rig = SliderRig(tester);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await pumpApp(
      tester,
      OsmlTheme(
        tokens: OsmlTokens.dark,
        child: ListView(
          controller: scroll,
          children: [
            const SizedBox(height: 300),
            Center(child: rig.slider()),
            const SizedBox(height: 900),
          ],
        ),
      ),
    );

    final finger = await tester.startGesture(rig.at(0.25));
    await finger.moveBy(const Offset(4, -60));
    await finger.moveBy(const Offset(4, -60));
    await finger.up();
    await tester.pump();

    expect(scroll.offset, greaterThan(50));
    expect(rig.reports, isEmpty);
  });

  testWidgets('a two-finger swipe on a trackpad moves nothing, also after a '
      'click', (tester) async {
    final rig = SliderRig(tester);
    await rig.show();
    await tester.tapAt(rig.at(0.25), kind: PointerDeviceKind.mouse);
    expect(rig.reports, ['changed 0.25']);
    rig.clearReports();

    final place = rig.at(0.5);
    final swipe = await tester.createGesture(kind: PointerDeviceKind.trackpad);
    await swipe.panZoomStart(place);
    await swipe.panZoomUpdate(place, pan: const Offset(30, 0));
    await swipe.panZoomUpdate(place, pan: const Offset(60, 0));
    await swipe.panZoomEnd();
    await tester.pump();

    expect(rig.reports, isEmpty);
  });
}

void _abandonedDragTests() {
  testWidgets('a drag the system takes away reports no new value, and the '
      'handle returns', (tester) async {
    final rig = SliderRig(tester);
    await rig.show();

    final finger = await rig.dragTo(0.25);
    await finger.cancel();
    await tester.pump();

    expect(rig.ends, ['cancelled 0.50']);
    expect(await rig.handle(), _around(0.5));
  });

  testWidgets('a caller that followed a drag gets the value from before it '
      'when the drag is taken away', (tester) async {
    final rig = SliderRig(tester);
    await rig.show(value: 0.6);

    final finger = await rig.dragTo(0.25);
    await rig.show(value: 0.25);
    await finger.moveTo(rig.at(0.1));
    await rig.show(value: 0.1);
    await finger.cancel();

    expect(rig.ends, ['cancelled 0.60']);
  });

  for (final enabledAgain in [false, true]) {
    testWidgets('one disabled ${enabledAgain ? 'for a moment ' : ''}while it '
        'is dragged reports nothing more', (tester) async {
      final rig = SliderRig(tester);
      await rig.show();
      final finger = await rig.dragTo(0.25);
      final reports = [...rig.reports];

      await rig.show(enabled: false);
      if (enabledAgain) {
        await rig.show();
        expect(await rig.handle(), _around(0.5));
      }
      await finger.moveTo(rig.at(0.75));
      await finger.up();
      await tester.pump();

      expect(reports, contains('changing 0.25'));
      expect(rig.reports, reports);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('one taken away while it is dragged reports nothing more and '
      'does not fail', (tester) async {
    final rig = SliderRig(tester);
    await rig.show();
    final finger = await rig.dragTo(0.25);
    final reports = [...rig.reports];

    await showPressables(tester, const []);
    await finger.up();
    await tester.pump();

    expect(reports, contains('changing 0.25'));
    expect(rig.reports, reports);
    expect(tester.takeException(), isNull);
  });
}

void _keyboardTests() {
  testWidgets('an arrow key moves it by one step and reports that once', (
    tester,
  ) async {
    final rig = SliderRig(tester);
    await rig.show();
    await pressKey(tester, LogicalKeyboardKey.tab);

    for (final (key, report) in [
      (LogicalKeyboardKey.arrowRight, 'changed 0.55'),
      (LogicalKeyboardKey.arrowUp, 'changed 0.55'),
      (LogicalKeyboardKey.arrowLeft, 'changed 0.45'),
      (LogicalKeyboardKey.arrowDown, 'changed 0.45'),
    ]) {
      rig.clearReports();
      await pressKey(tester, key);
      expect(rig.reports, [report], reason: key.keyLabel);
    }
  });

  testWidgets('a held arrow key goes on from each new value', (tester) async {
    final rig = SliderRig(tester);
    await rig.show();
    await pressKey(tester, LogicalKeyboardKey.tab);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await rig.show(value: 0.55);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
    await rig.show(value: 0.6);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);

    expect(rig.reports, ['changed 0.55', 'changed 0.60', 'changed 0.65']);
  });

  testWidgets('a step stops at the end of the line, and one more reports '
      'nothing', (tester) async {
    final rig = SliderRig(tester);

    for (final (value, key, reports) in [
      (0.98, LogicalKeyboardKey.arrowRight, ['changed 1.00']),
      (1.0, LogicalKeyboardKey.arrowRight, <String>[]),
      (0.02, LogicalKeyboardKey.arrowLeft, ['changed 0.00']),
      (0.0, LogicalKeyboardKey.arrowLeft, <String>[]),
    ]) {
      await rig.show(value: value);
      if (!isSliderFocused()) await pressKey(tester, LogicalKeyboardKey.tab);
      rig.clearReports();
      await pressKey(tester, key);
      expect(rig.reports, reports, reason: '$value');
    }
  });
}

void _focusTests() {
  testWidgets('the arrow keys leave the focus on it at the end of the line and '
      'while the value is unknown', (tester) async {
    final rig = SliderRig(tester);
    final pressable = Pressables();
    Future<void> show(double? value) =>
        showPressables(tester, [rig.slider(value: value), pressable('next')]);
    await show(1);
    await pressKey(tester, LogicalKeyboardKey.tab);
    expect(isSliderFocused(), isTrue);

    await pressKey(tester, LogicalKeyboardKey.arrowRight);
    expect(isSliderFocused(), isTrue);

    await show(null);
    await pressKey(tester, LogicalKeyboardKey.arrowRight);
    expect(isSliderFocused(), isTrue);
    expect(rig.reports, isEmpty);

    await show(0.5);
    await pressKey(tester, LogicalKeyboardKey.arrowRight);
    expect(rig.reports, ['changed 0.55']);
  });

  testWidgets('a ring runs along its target of 48 pixels while the keyboard '
      'is on it', (tester) async {
    final rig = SliderRig(tester);
    final ink = OsmlTokens.dark.color(.firstInk);
    await rig.show();
    expect(rig.target.size, const Size(200, 48));
    expect((await boundsOf(tester, ink))?.height ?? 0, lessThan(24));

    await pressKey(tester, LogicalKeyboardKey.tab);

    final ring = (await boundsOf(tester, ink))!;
    expect(ring.top, rig.target.top);
    expect(ring.bottom, rig.target.bottom);
    expect(ring.right, rig.target.right);
  });
}

void _lookTests() {
  for (final (look, height) in [(LineLook.thin, 20), (LineLook.typed, 28)]) {
    testWidgets('the handle of a ${look.name} line is $height pixels high and '
        'stands at the value', (tester) async {
      final rig = SliderRig(tester);

      for (final value in [0.0, 0.3, 1.0]) {
        await rig.show(value: value, look: look);

        final ink = OsmlTokens.dark.color(.text);
        final handle = (await boundsOf(tester, ink))!;
        expect(handle.height, closeTo(height, 3));
        expect(await rig.handle(), _around(value));
      }

      await rig.show(value: null, look: look);
      expect(await rig.handle(), isNull);
    });
  }

  testWidgets('the handle has the colour of a press while it is dragged, and '
      'a disabled slider is all muted', (tester) async {
    final rig = SliderRig(tester);
    Future<bool> shows(OsmlColor ink) => _shows(tester, ink);
    await rig.show();
    expect(await shows(.text), isTrue);
    expect(await shows(.tap), isFalse);

    final finger = await rig.dragTo(0.25);
    expect(await shows(.text), isFalse);
    expect(await shows(.tap), isTrue);

    await finger.up();
    await tester.pump();
    expect(await shows(.text), isTrue);
    expect(await shows(.tap), isFalse);

    await rig.show(enabled: false);
    expect(await shows(.text), isFalse);
    expect(await shows(.firstInk), isFalse);
    expect(await shows(.textMuted), isTrue);
  });

  testWidgets('the handle loses the colour of a press also when it is let go '
      'at the value the caller already shows', (tester) async {
    final rig = SliderRig(tester);
    await rig.show();
    final finger = await rig.dragTo(0.25);
    await rig.show(value: 0.25);
    expect(await _shows(tester, .tap), isTrue);

    await finger.up();
    await tester.pump();

    expect(await _shows(tester, .tap), isFalse);
    expect(await _shows(tester, .text), isTrue);
    expect(await rig.handle(), _around(0.25));
  });
}

void _screenReaderTests() {
  testWidgets('a screen reader finds a slider, hears its value in the words of '
      'the caller and moves it by one step', (tester) async {
    final rig = SliderRig(tester);
    await rig.show(value: 108 / 252, step: 0.1);

    final spoken = spokenAs('Position');
    expect(spoken.flagsCollection.isSlider, isTrue);
    expect(spoken.value, '1:48 of 4:12');
    expect(spoken.increasedValue, '2:13 of 4:12');
    expect(spoken.decreasedValue, '1:23 of 4:12');

    tester.semantics.increase(find.semantics.byLabel('Position'));
    tester.semantics.decrease(find.semantics.byLabel('Position'));
    expect(rig.reports, ['changed 0.53', 'changed 0.33']);
  });

  testWidgets('with an unknown value a screen reader hears the name alone and '
      'has nothing to move, nor has a finger', (tester) async {
    final rig = SliderRig(tester);
    await rig.show(value: null);

    final spoken = spokenAs('Position');
    expect(spoken.label, 'Position');
    expect(spoken.value, isEmpty);
    expect(spoken.hasAction(SemanticsAction.increase), isFalse);
    expect(spoken.hasAction(SemanticsAction.decrease), isFalse);

    await tester.tapAt(rig.at(0.25));
    await (await rig.dragTo(0.25)).up();
    await tester.pump();
    expect(rig.reports, isEmpty);
  });
}

void _disabledTests() {
  testWidgets('a disabled one still says its value, and takes no finger and no '
      'focus', (tester) async {
    final rig = SliderRig(tester);
    await rig.show(enabled: false);

    final spoken = spokenAs('Position');
    expect(spoken.value, '2:06 of 4:12');
    expect(spoken.flagsCollection.isEnabled, Tristate.isFalse);
    expect(spoken.hasAction(SemanticsAction.increase), isFalse);
    expect(spoken.hasAction(SemanticsAction.decrease), isFalse);

    await tester.tapAt(rig.at(0.25));
    await (await rig.dragTo(0.75)).up();
    await pressKey(tester, LogicalKeyboardKey.tab);
    expect(isSliderFocused(), isFalse);
    await pressKey(tester, LogicalKeyboardKey.arrowRight);
    expect(rig.reports, isEmpty);
  });
}
