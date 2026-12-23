import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/ui/common/confirm_prompt.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../design/panel_stage.dart';
import '../design/print_piece.dart' show linesOf;

void main() {
  setUpAll(loadAppFonts);

  _answerTests();
  _pressedTwiceTests();
  _cancelTests();
  _nextPromptTests();
  _bodyTests();
  _emphasisTests();
  _focusTests();
  _areaTests();
}

Finder _button(String label) =>
    find.byWidgetPredicate((it) => it is Button && it.label == label);

/// A stage with prompts over it, and what they were answered with, in that
/// order. The closures of a prompt itself give an answer of their own.
class _Asking {
  _Asking(this._tester) : stage = PanelStage(_tester);

  final WidgetTester _tester;
  final PanelStage stage;
  final answers = <String>[];

  ConfirmPrompt prompt({
    String title = 'Delete 3 tracks?',
    String body = 'Removed from the server.',
    bool destructive = true,
  }) => ConfirmPrompt(
    title: title,
    body: body,
    confirmLabel: 'Delete',
    destructive: destructive,
    onConfirm: () => answers.add('confirm of the prompt itself'),
    onCancel: () => answers.add('cancel of the prompt itself'),
  );

  Future<void> ask(
    ConfirmPrompt prompt, {
    VoidCallback? onConfirm,
    VoidCallback? onCancel,
  }) {
    push(prompt, onConfirm: onConfirm, onCancel: onCancel);
    return _tester.pumpAndSettle();
  }

  /// Without a callback the answer is noted.
  void push(
    ConfirmPrompt prompt, {
    VoidCallback? onConfirm,
    VoidCallback? onCancel,
  }) => unawaited(
    Navigator.of(stage.contextOf('opener'), rootNavigator: true).push(
      ConfirmPromptRoute(
        area: stage.area,
        prompt: prompt,
        onConfirm: onConfirm ?? () => answers.add('confirm'),
        onCancel: onCancel ?? () => answers.add('cancel'),
      ),
    ),
  );

  Future<void> press(String label) async {
    await _tester.tap(_button(label));
    await _tester.pumpAndSettle();
  }
}

void _answerTests() {
  testWidgets('each button closes the dialog and answers the active prompt '
      'through the callback it was given', (tester) async {
    final asking = _Asking(tester);
    await asking.stage.show();
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final commands = container.read(promptCommandsProvider);

    for (final (label, answer) in const [
      ('Delete', 'confirm of the prompt itself'),
      ('Cancel', 'cancel of the prompt itself'),
    ]) {
      final prompt = asking.prompt();
      commands.publish(prompt);
      await asking.ask(
        prompt,
        onConfirm: () => commands.confirm(prompt),
        onCancel: () => commands.cancel(prompt),
      );
      await asking.press(label);

      expect(find.byType(Dialog), findsNothing, reason: label);
      expect(container.read(activePromptProvider), isNull, reason: label);
      expect(asking.answers, [answer], reason: label);
      asking.answers.clear();
    }
  });
}

void _pressedTwiceTests() {
  testWidgets('a second press on a button, before the next frame, while the '
      'dialog fades or by key, answers nothing more and leaves the panel below '
      'open', (tester) async {
    final asking = _Asking(tester);
    final stage = asking.stage;
    await stage.show();
    await stage.open(stage.panelOf(['below']));

    Future<void> endsWith(String answer, String reason) async {
      await tester.pumpAndSettle();
      expect(asking.answers, [answer], reason: reason);
      expect(find.byType(Dialog), findsNothing, reason: reason);
      expect(stage.shows('below'), isTrue, reason: reason);
      asking.answers.clear();
    }

    for (final (first, second, answer) in const [
      ('Delete', 'Delete', 'confirm'),
      ('Delete', 'Cancel', 'confirm'),
      ('Cancel', 'Cancel', 'cancel'),
      ('Cancel', 'Delete', 'cancel'),
    ]) {
      for (final isFading in [false, true]) {
        await asking.ask(asking.prompt());
        final place = tester.getCenter(_button(second));
        await tester.tap(_button(first));
        if (isFading) {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.tapAt(place);
        await endsWith(answer, '$first, then $second, fading: $isFading');
      }
    }

    // Unlike a tap, a second key arrives also before the next frame.
    for (final (tabs, answer) in const [(0, 'cancel'), (1, 'confirm')]) {
      await asking.ask(asking.prompt());
      for (var tab = 0; tab < tabs; tab++) {
        await pressKey(tester, LogicalKeyboardKey.tab);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await endsWith(answer, 'Enter twice, for $answer');
    }
  });
}

void _cancelTests() {
  testWidgets('back, Escape, a press on the scrim, the dismiss of a screen '
      'reader, a closing area and a frame that goes each cancel once', (
    tester,
  ) async {
    final asking = _Asking(tester);
    await asking.stage.show();

    final ways = {
      ...cancels,
      'the area closes': (WidgetTester _) async {
        expect(asking.stage.area.close(), isTrue);
      },
      // The last one, as nothing is left to ask from.
      'the frame goes': (WidgetTester _) => asking.stage.removeFrame(),
    };
    for (final MapEntry(key: way, value: cancel) in ways.entries) {
      await asking.ask(asking.prompt());
      expect(find.byType(Dialog), findsOneWidget, reason: way);

      await cancel(tester);
      await tester.pumpAndSettle();

      expect(find.byType(Dialog), findsNothing, reason: way);
      expect(asking.answers, ['cancel'], reason: way);
      asking.answers.clear();
    }
  });
}

void _nextPromptTests() {
  testWidgets('an answer may open the next prompt, which stays open until it '
      'is answered itself', (tester) async {
    final asking = _Asking(tester);
    await asking.stage.show();

    final ways = <String, Future<void> Function()>{
      'confirm': () => tester.tap(_button('Delete')),
      'cancel': () => tester.tap(_button('Cancel')),
      'Escape': () => tester.sendKeyEvent(LogicalKeyboardKey.escape),
    };
    for (final MapEntry(key: way, value: answer) in ways.entries) {
      void askNext() => asking.push(asking.prompt(title: 'And the files?'));
      await asking.ask(asking.prompt(), onConfirm: askNext, onCancel: askNext);
      await answer();
      await tester.pumpAndSettle();

      expect(find.byType(Dialog), findsOneWidget, reason: way);
      expect(spokenOnOpening(), 'And the files?', reason: way);
      expect(asking.answers, isEmpty, reason: way);

      await asking.press('Delete');
      expect(find.byType(Dialog), findsNothing, reason: way);
      expect(asking.answers, ['confirm'], reason: way);
      asking.answers.clear();
    }
  });
}

/// The lines of the dialog that are in sight, where they stand in the window.
Map<String, Rect> _lines(WidgetTester tester) {
  final dialog = find.byType(Dialog);
  final corner = tester.getTopLeft(dialog);
  return {
    for (final (:text, :rect) in linesOf(tester, dialog))
      text: rect.shift(corner),
  };
}

void _bodyTests() {
  testWidgets('the title names the dialog, and the body keeps its line breaks '
      'and its empty line', (tester) async {
    final asking = _Asking(tester);
    await asking.stage.show();
    await asking.ask(
      asking.prompt(
        title: 'Delete 2 tracks?',
        body: 'Salt Line\nVelvet Notes\n\nGone for good.',
      ),
    );

    expect(spokenOnOpening(), 'Delete 2 tracks?');
    final lines = _lines(tester);
    expect(
      lines.keys,
      containsAllInOrder(['Salt Line', 'Velvet Notes', 'Gone for good.']),
    );
    final first = lines['Salt Line']!.top;
    final second = lines['Velvet Notes']!.top;
    final afterEmpty = lines['Gone for good.']!.top;
    expect(second, greaterThan(first + 10));
    expect(afterEmpty - second, closeTo(2 * (second - first), 2));
  });

  testWidgets('a body that is too long scrolls to its last line above the '
      'buttons, which stay', (tester) async {
    final asking = _Asking(tester);
    await asking.stage.show();
    await asking.ask(
      asking.prompt(
        body: [for (var i = 1; i <= 60; i++) 'Track $i'].join('\n'),
      ),
    );

    expect(_lines(tester), contains('Track 1'));
    expect(_lines(tester), isNot(contains('Track 60')));
    final delete = tester.getRect(_button('Delete'));

    await tester.drag(find.byType(Dialog), const Offset(0, -4000));
    await tester.pumpAndSettle();
    expect(_lines(tester), isNot(contains('Track 1')));
    expect(_lines(tester)['Track 60']!.bottom, lessThan(delete.top));
    expect(tester.getRect(_button('Delete')), delete);

    await asking.press('Delete');
    expect(asking.answers, ['confirm']);
  });
}

void _emphasisTests() {
  testWidgets('Cancel stands first, and is the emphasized button of a '
      'destructive prompt only', (tester) async {
    final asking = _Asking(tester);
    await asking.stage.show();

    for (final (destructive, cancel, confirm) in const [
      (true, ButtonKind.primary, ButtonKind.destructive),
      (false, ButtonKind.outlined, ButtonKind.primary),
    ]) {
      await asking.ask(asking.prompt(destructive: destructive));

      final reason = 'destructive: $destructive';
      ButtonKind kindOf(String label) =>
          tester.widget<Button>(_button(label)).kind;
      expect(kindOf('Cancel'), cancel, reason: reason);
      expect(kindOf('Delete'), confirm, reason: reason);
      expect(
        tester.getRect(_button('Cancel')).right,
        lessThan(tester.getRect(_button('Delete')).left),
        reason: reason,
      );
      expect(
        tester.widget<Dialog>(find.byType(Dialog)).isDestructive,
        destructive,
      );
      await asking.press('Cancel');
    }
  });
}

void _focusTests() {
  testWidgets('Enter cancels a destructive prompt that has just opened, and '
      'does nothing in another one until a button is reached', (tester) async {
    final asking = _Asking(tester);
    await asking.stage.show();

    await asking.ask(asking.prompt());
    await pressKey(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(asking.answers, ['cancel']);
    expect(find.byType(Dialog), findsNothing);
    asking.answers.clear();

    await asking.ask(asking.prompt(destructive: false));
    await pressKey(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(asking.answers, isEmpty);
    expect(asking.stage.parts.reports, isEmpty);
    expect(find.byType(Dialog), findsOneWidget);

    // From Cancel, the first one, to the confirm button.
    await pressKey(tester, LogicalKeyboardKey.tab);
    await pressKey(tester, LogicalKeyboardKey.tab);
    await pressKey(tester, LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(asking.answers, ['confirm']);
  });
}

void _areaTests() {
  testWidgets('a prompt is in the area it was given: the bar below it works '
      'and the page behind it is blurred', (tester) async {
    final asking = _Asking(tester);
    final stage = asking.stage;
    await stage.show();
    await asking.ask(asking.prompt());
    expect(stage.area.pageCover.value, PageCover.blurred);

    await stage.pressAt(targetOf(tester, 'player').center);
    await stage.pressAt(targetOf(tester, 'tabs').center);
    expect(stage.parts.reports, ['player: tap', 'tabs: tap']);
    expect(find.byType(Dialog), findsOneWidget);
    expect(asking.answers, isEmpty);

    await asking.press('Cancel');
    expect(stage.area.pageCover.value, PageCover.none);
  });
}
