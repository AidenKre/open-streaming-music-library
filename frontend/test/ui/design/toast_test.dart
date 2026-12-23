import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/toast.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import 'print_piece.dart';
import 'toast_stage.dart';

const _awayFromIt = Offset(10, 10);

void main() {
  setUpAll(loadAppFonts);

  _timeTests();
  _standingStillTests();
  _replacedTests();
  _buttonTests();
  _spokenTests();
  _layoutTests();
  _paintedTests();
}

/// Expects that the toast on [stage] is there for [milliseconds] more, and then
/// ends.
Future<void> _expectEndsIn(
  WidgetTester tester,
  ToastStage stage,
  int milliseconds, {
  String? reason,
}) async {
  await letPass(tester, milliseconds - 100);
  expect(stage.isShowing, isTrue, reason: reason);
  await letPass(tester, 100);
  expect(stage.isShowing, isFalse, reason: reason);
}

void _askFor(
  WidgetTester tester,
  FakeAccessibilityFeatures features, {
  required bool semantics,
}) {
  final dispatcher = tester.platformDispatcher
    ..accessibilityFeaturesTestValue = features
    ..semanticsEnabledTestValue = semantics;
  addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
  addTearDown(dispatcher.clearSemanticsEnabledTestValue);
}

void _timeTests() {
  for (final (name, features, semantics, plain, withButton) in [
    ('', const FakeAccessibilityFeatures(), false, 4000, 8000),
    (
      ' with a screen reader on',
      const FakeAccessibilityFeatures(accessibleNavigation: true),
      false,
      8000,
      16000,
    ),
    (
      ' with a screen reader on that only turns semantics on',
      const FakeAccessibilityFeatures(),
      true,
      8000,
      16000,
    ),
    (
      ' with reduced motion',
      const FakeAccessibilityFeatures(disableAnimations: true),
      false,
      4000,
      8000,
    ),
  ]) {
    testWidgets('a toast$name ends once after ${plain ~/ 1000} seconds, and '
        'after ${withButton ~/ 1000} with a button', (tester) async {
      _askFor(tester, features, semantics: semantics);
      final stage = ToastStage(tester)..put('plain', detail: 'A second line.');
      await stage.open();
      await _expectEndsIn(tester, stage, plain);

      stage.put('with a button', hasButton: true);
      await tester.pump();
      await _expectEndsIn(tester, stage, withButton);

      await letPass(tester, 60000);
      expect(stage.reports, ['plain ended', 'with a button ended']);

      // A test may not end with semantics that the platform has turned on.
      tester.platformDispatcher.semanticsEnabledTestValue = false;
    });
  }

  testWidgets('a toast that is built again with another text keeps its time', (
    tester,
  ) async {
    final stage = ToastStage(tester)..put('one');
    await stage.open();
    await letPass(tester, 3000);

    stage.put('one', title: '5 added tracks cleared.');
    await tester.pump();

    await _expectEndsIn(tester, stage, 1000);
  });
}

void _standingStillTests() {
  testWidgets('the time of a toast stands still while a mouse is over any '
      'part of it, and then goes on', (tester) async {
    final stage = ToastStage(tester)..put('one');
    await stage.open();
    final mouse = await mouseAt(tester, _awayFromIt);
    addTearDown(mouse.removePointer);
    await letPass(tester, 3000);

    await mouse.moveTo(stage.place.bottomLeft + const Offset(4, -4));
    await letPass(tester, 60000);
    expect(stage.isShowing, isTrue);

    await mouse.moveTo(_awayFromIt);
    await _expectEndsIn(tester, stage, 1000);
  });

  testWidgets('the time of a toast stands still while the keyboard is on its '
      'button, and then goes on', (tester) async {
    final stage = ToastStage(tester)..put('one', hasButton: true);
    await stage.open();
    await letPass(tester, 6000);

    await pressKey(tester, LogicalKeyboardKey.tab);
    await letPass(tester, 60000);
    expect(stage.isShowing, isTrue);

    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
    await _expectEndsIn(tester, stage, 2000);
  });

  testWidgets('only the time in which neither the mouse nor the keyboard is '
      'on a toast counts', (tester) async {
    final stage = ToastStage(tester)..put('one', hasButton: true);
    await stage.open();
    final mouse = await mouseAt(tester, _awayFromIt);
    addTearDown(mouse.removePointer);

    Future<void> point() => mouse.moveTo(stage.place.center);
    Future<void> leave() => mouse.moveTo(_awayFromIt);
    Future<void> focus() => tester.sendKeyEvent(LogicalKeyboardKey.tab);
    Future<void> blur() async => FocusManager.instance.primaryFocus!.unfocus();
    // Between these steps 1200, 700, 1500, 900 and 1700 ms count: 6 seconds.
    for (final (step, act, milliseconds) in [
      ('at first', null, 1200),
      ('mouse on', point, 5000),
      ('keyboard on too', focus, 5000),
      ('mouse off', leave, 5000),
      ('keyboard off', blur, 700),
      ('keyboard on', focus, 5000),
      ('mouse on too', point, 5000),
      ('keyboard off first', blur, 5000),
      ('mouse off last', leave, 1500),
      ('mouse on again', point, 5000),
      ('mouse off again', leave, 900),
      ('keyboard on again', focus, 5000),
      ('keyboard off again', blur, 1700),
    ]) {
      await act?.call();
      await tester.pump();
      await letPass(tester, milliseconds);
      expect(stage.isShowing, isTrue, reason: step);
    }

    await _expectEndsIn(tester, stage, 2000);
    expect(stage.reports, ['one ended']);
  });
}

void _replacedTests() {
  testWidgets('a toast that takes the place of another starts its own time, '
      'also with the same text, and the first one never ends', (tester) async {
    final stage = ToastStage(tester)..put('first');
    await stage.open();
    await letPass(tester, 3000);

    stage.put('second');
    await tester.pump();
    expect(find.byType(Toast), findsOneWidget);
    await _expectEndsIn(tester, stage, 4000);

    await letPass(tester, 60000);
    expect(stage.reports, ['second ended']);
  });
}

void _buttonTests() {
  testWidgets('the button of a toast calls its callback for a finger, a key '
      'and a screen reader, after the toast has ended', (tester) async {
    final stage = ToastStage(tester);
    await stage.open();
    for (final (name, press) in [
      ('finger', () => tester.tap(find.text('UNDO', findRichText: true))),
      (
        'key',
        () async {
          await pressKey(tester, LogicalKeyboardKey.tab);
          await pressKey(tester, LogicalKeyboardKey.enter);
        },
      ),
      (
        'reader',
        () async => tester.semantics.tap(find.semantics.byLabel('Undo')),
      ),
    ]) {
      stage
        ..reports.clear()
        ..put(name, hasButton: true);
      await tester.pump();

      await press();
      await letPass(tester, 60000);

      expect(stage.reports, ['$name ended', '$name pressed']);
      expect(stage.isShowing, isFalse);
    }
  });

  testWidgets('a button that is pressed twice before the toast has gone runs '
      'once', (tester) async {
    final stage = ToastStage(tester)..put('one', hasButton: true);
    await stage.open();
    final button = find.text('UNDO', findRichText: true);

    await tester.tap(button);
    await tester.tap(button);
    await letPass(tester, 60000);

    expect(stage.reports, ['one ended', 'one pressed']);
  });

  testWidgets('a toast that the callback of a button shows stays for its own '
      'time', (tester) async {
    final stage = ToastStage(tester)..put('first', hasButton: true);
    stage.whenPressed = () => stage.put('second');
    await stage.open();
    await letPass(tester, 7000);

    await tester.tap(find.text('UNDO', findRichText: true));
    await tester.pump();

    expect(stage.isShowing, isTrue);
    await _expectEndsIn(tester, stage, 4000);
    expect(stage.reports, ['first ended', 'first pressed', 'second ended']);
  });

  testWidgets('a press beside the button reaches neither the button nor what '
      'is behind the toast', (tester) async {
    final stage = ToastStage(tester)..put('one', hasButton: true);
    await stage.open();

    for (final at in [
      stage.place.topLeft + const Offset(4, 4),
      stage.place.center,
      stage.place.bottomRight - const Offset(4, 4),
    ]) {
      await tester.tapAt(at);
    }

    expect(stage.pressesBehind, 0);
    expect(stage.reports, isEmpty);
  });
}

void _spokenTests() {
  testWidgets('a screen reader announces both lines of a toast when it '
      'appears, and again for one that says the same', (tester) async {
    final stage = ToastStage(tester);
    await stage.open();

    final announced = <int>{};
    for (final name in ['first', 'second']) {
      stage.put(
        name,
        title: '“Hollow Road” plays next.',
        detail: 'After “Night Drive”.',
        hasButton: true,
      );
      await tester.pump();

      const words = '“Hollow Road” plays next.\nAfter “Night Drive”.';
      expect(spokenLabels(tester), [words, 'Undo'], reason: name);
      expect(spokenNode(words), isSemantics(isLiveRegion: true));
      announced.add(spokenNode(words).id);
    }
    expect(announced, hasLength(2), reason: 'each is a live region of its own');
  });
}

void _layoutTests() {
  testWidgets('a toast is as high with one line as with two, and a line alone '
      'stands in the middle', (tester) async {
    final stage = ToastStage(tester);
    await stage.open();
    final toast = find.byType(Toast);
    Future<List<double>> middlesOf({String? detail}) async {
      stage.put('$detail', title: 'Queue cleared.', detail: detail);
      await tester.pump();
      expect(stage.place.size, const Size(370, 58), reason: '$detail');
      return [for (final line in linesOf(tester, toast)) line.rect.center.dy];
    }

    expect(await middlesOf(), [closeTo(29, 1.5)]);
    expect(await middlesOf(detail: 'All of it.'), [
      closeTo(17.4, 2),
      closeTo(37, 2),
    ]);
  });

  testWidgets('the texts of a toast grow with the system up to 130%, and long '
      'ones go on in more lines beside the button', (tester) async {
    final stage = ToastStage(tester);
    await stage.open();
    final toast = find.byType(Toast);
    Future<List<Size>> sizesAt(double scale) async {
      setTextScale(tester, scale);
      stage.put('short $scale', detail: 'All.', hasButton: true);
      await tester.pump();
      return textSizesIn(tester, toast);
    }

    final plain = await sizesAt(1);
    final large = await sizesAt(1.3);
    for (final (index, size) in plain.indexed) {
      expect(large[index].width, closeTo(size.width * 1.3, 2));
    }
    expect(await sizesAt(2), large);

    const title = '“A Long Way Down to the Harbour Lights” plays next.';
    const detail = 'After “The Last Train Out of Lantern Coast”.';
    stage.put('long', title: title, detail: detail, hasButton: true);
    await tester.pump();

    expect(tester.takeException(), isNull);
    final lines = linesOf(tester, toast);
    final inside = (Offset.zero & stage.place.size).inflate(0.1);
    final button = lines.singleWhere((line) => line.text == 'UNDO').rect;
    for (final (:text, :rect) in lines) {
      expect(inside.expandToInclude(rect), inside, reason: text);
      if (text != 'UNDO') expect(rect.overlaps(button), isFalse, reason: text);
    }
    final words = lines.map((line) => line.text).join(' ');
    for (final word in '$title $detail'.split(' ')) {
      expect(words, contains(word));
    }
  });
}

void _paintedTests() {
  testWidgets('a toast is paper in a closed frame, over a hatched print that '
      'shows below it', (tester) async {
    await pumpPiece(
      tester,
      Toast(
        key: const ValueKey('toast'),
        title: 'Queue cleared.',
        onEnd: () {},
      ),
      width: 370,
      tokens: plainInks,
    );

    final painting = await paintingOf(tester);
    for (final (part, place) in const [
      ('the frame', Rect.fromLTRB(20, -4, 350, 4)),
      ('the hatched print', Rect.fromLTRB(20, 61, 350, 64)),
    ]) {
      expect(
        painting.boundsOf(blueInk, within: place),
        isNotNull,
        reason: part,
      );
    }
    expect(
      painting.colorAt(const Offset(8, 29)),
      plainInks.color(.panelAlt),
      reason: 'the paper',
    );
  });
}
