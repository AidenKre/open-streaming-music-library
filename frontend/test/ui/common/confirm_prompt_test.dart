import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/ui/common/confirm_prompt.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/focus_ring.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:frontend/ui/design/torn_sheet.dart';
import 'package:riverpod/riverpod.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/uneven_text_scaler.dart';
import '../design/panel_stage.dart';
import '../design/print_piece.dart' show linesOf;

void main() {
  setUpAll(loadAppFonts);

  _answerTests();
  _pressedTwiceTests();
  _cancelTests();
  _nextPromptTests();
  _bodyTests();
  _marginTests();
  _warningTests();
  _warningInSightTests();
  _largeTextTests();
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
    String? warning,
    bool destructive = true,
  }) => ConfirmPrompt(
    title: title,
    body: body,
    warning: warning,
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
    asker(prompt, onConfirm: onConfirm, onCancel: onCancel)();
    return _tester.pumpAndSettle();
  }

  /// What asks [prompt], also while the tester is busy with a tap. Without a
  /// callback the answer is noted.
  VoidCallback asker(
    ConfirmPrompt prompt, {
    VoidCallback? onConfirm,
    VoidCallback? onCancel,
  }) {
    final navigator = Navigator.of(
      stage.contextOf('opener'),
      rootNavigator: true,
    );
    final area = stage.area;
    return () => unawaited(
      navigator.push(
        ConfirmPromptRoute(
          area: area,
          prompt: prompt,
          onConfirm: onConfirm ?? () => answers.add('confirm'),
          onCancel: onCancel ?? () => answers.add('cancel'),
        ),
      ),
    );
  }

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
  testWidgets('a second press on a button, by touch, by key or by a screen '
      'reader, answers nothing more and leaves the panel below open', (
    tester,
  ) async {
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

    for (final (tabs, answer) in const [(0, 'cancel'), (1, 'confirm')]) {
      await asking.ask(asking.prompt());
      for (var tab = 0; tab < tabs; tab++) {
        await pressKey(tester, LogicalKeyboardKey.tab);
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await endsWith(answer, 'Enter twice, for $answer');
    }

    // Before the next frame, a second press of a screen reader still arrives.
    for (final (label, answer) in const [
      ('Cancel', 'cancel'),
      ('Delete', 'confirm'),
    ]) {
      await asking.ask(asking.prompt());
      final target = find.semantics.byLabel(label);
      tester.semantics.tap(target);
      tester.semantics.tap(target);
      await endsWith(answer, '$label twice by a screen reader');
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
      final askNext = asking.asker(asking.prompt(title: 'And the files?'));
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
    expect(second - first, closeTo(21, 0.6));
    expect(afterEmpty - second, closeTo(42, 0.6));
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

void _marginTests() {
  testWidgets('the body stands further from the title in a destructive prompt, '
      'and it or its warning further from the buttons in any other', (
    tester,
  ) async {
    final asking = _Asking(tester);
    await asking.stage.show();

    for (final (destructive, below, above) in const [
      (true, 96, 32),
      (false, 88, 40),
    ]) {
      await asking.ask(
        asking.prompt(body: 'Salt Line', destructive: destructive),
      );

      final reason = 'destructive: $destructive';
      final line = _lines(tester)['Salt Line']!;
      final paper = tester.getRect(find.byType(TornSheet));
      final cancel = tester.getRect(_button('Cancel'));
      expect(line.top - paper.top, closeTo(below, 1), reason: reason);
      expect(cancel.top - line.bottom, closeTo(above, 1), reason: reason);
      await asking.press('Cancel');

      await asking.ask(
        asking.prompt(
          body: 'Salt Line',
          warning: 'Gone for good.',
          destructive: destructive,
        ),
      );
      final warned = _lines(tester);
      final warning = warned['Gone for good.']!;
      expect(warning.top - warned['Salt Line']!.bottom, closeTo(16, 1));
      expect(
        tester.getRect(_button('Cancel')).top - warning.bottom,
        closeTo(above, 1),
        reason: reason,
      );
      await asking.press('Cancel');
    }
  });
}

void _largeTextTests() {
  testWidgets('the lines of a warning grow with the text as the parts beside '
      'it do, also where large letters grow less', (tester) async {
    const words =
        'Removed from the server and from every device for good, with '
        'each download of it.';
    final asking = _Asking(tester);
    await asking.stage.show(
      window: const Size(1280, 800),
      textScaler: const UnevenTextScaler(),
    );
    await asking.ask(asking.prompt(warning: words));

    final warning = tester.renderObject<RenderParagraph>(
      find.descendant(of: find.text(words), matching: find.byType(RichText)),
    );
    expect(warning.constraints.maxWidth, moreOrLessEquals(300, epsilon: 0.1));
  });
}

void _warningTests() {
  testWidgets('a warning stands below the body in the error ink, behind a sign '
      'that is read with it, and without one there is neither', (tester) async {
    const words = 'Gone for good.';
    final asking = _Asking(tester);
    await asking.stage.show();
    final sign = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(Sign),
    );

    for (final destructive in [true, false]) {
      final reason = 'destructive: $destructive';
      await asking.ask(
        asking.prompt(
          body: 'Salt Line',
          warning: words,
          destructive: destructive,
        ),
      );

      final lines = _lines(tester);
      final body = lines['Salt Line']!;
      final warning = lines[words]!;
      expect(warning.top, greaterThan(body.bottom), reason: reason);
      expect(warning.left - body.left, closeTo(22, 1), reason: reason);
      expect(
        tester.widget<Text>(find.text(words)).style!.color,
        OsmlTokens.dark.color(.error),
        reason: reason,
      );
      final Sign(sign: drawn, :ink) = tester.widget<Sign>(sign);
      expect((drawn, ink), (OsmlSign.close, OsmlColor.error), reason: reason);
      expect(tester.getRect(sign).right, lessThan(warning.left));
      expect(
        find.semantics.byLabel('Warning\n$words'),
        findsOne,
        reason: reason,
      );
      await asking.press('Cancel');

      await asking.ask(
        asking.prompt(body: 'Salt Line', destructive: destructive),
      );
      expect(sign, findsNothing, reason: reason);
      expect(_lines(tester), isNot(contains(words)), reason: reason);
      await asking.press('Cancel');
    }
  });

  testWidgets('the lines of a warning stand a little closer than those of the '
      'body', (tester) async {
    final asking = _Asking(tester);
    await asking.stage.show();
    await asking.ask(asking.prompt(warning: 'Gone for good.\nReally.'));

    final lines = _lines(tester);
    expect(
      lines['Really.']!.top - lines['Gone for good.']!.top,
      closeTo(20, 0.6),
    );
  });
}

void _warningInSightTests() {
  const words = 'Gone for good.';
  final long = [for (var i = 1; i <= 60; i++) 'Track $i'].join('\n');

  testWidgets('the warning of a body that is too long is in sight when the '
      'dialog opens, and stays there while the body scrolls', (tester) async {
    final asking = _Asking(tester);
    for (final (window, bar) in const [
      (compactWindow, compactBar),
      (wideWindow, wideBar),
    ]) {
      await asking.stage.show(window: window, heights: bar);
      for (final destructive in [true, false]) {
        final reason = 'destructive: $destructive, in $window';
        await asking.ask(
          asking.prompt(body: long, warning: words, destructive: destructive),
        );

        final opened = _lines(tester);
        final warning = opened[words]!;
        expect(opened, contains('Track 1'), reason: reason);
        expect(opened, isNot(contains('Track 60')), reason: reason);
        expect(
          warning.bottom,
          lessThan(tester.getRect(_button('Delete')).top),
          reason: reason,
        );

        await tester.dragFrom(
          opened['Track 1']!.center,
          const Offset(0, -4000),
        );
        await tester.pumpAndSettle();
        final scrolled = _lines(tester);
        expect(scrolled[words], warning, reason: reason);
        expect(
          scrolled['Track 60']!.bottom,
          lessThan(warning.top),
          reason: reason,
        );
        await asking.press('Cancel');
      }
    }
  });

  testWidgets('a warning too long for a low window scrolls on its own, and '
      'leaves the buttons in reach', (tester) async {
    final asking = _Asking(tester);
    await asking.stage.show(window: const Size(844, 390));
    await asking.ask(
      asking.prompt(
        body: 'Salt Line',
        warning: [for (var i = 1; i <= 20; i++) 'Reason $i'].join('\n'),
      ),
    );

    expect(tester.takeException(), isNull);
    final first = _lines(tester)['Reason 1']!;
    final delete = tester.getRect(_button('Delete'));
    expect(
      delete.bottom,
      lessThan(tester.getRect(find.byType(TornSheet)).bottom),
    );

    await tester.dragFrom(first.center, const Offset(0, -900));
    await tester.pumpAndSettle();
    expect(_lines(tester)['Reason 20']!.bottom, lessThan(delete.top));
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

  testWidgets('once a key was used, a destructive prompt opens with the focus '
      'ring around Cancel, and any other without one', (tester) async {
    final asking = _Asking(tester);
    await asking.stage.show();
    bool hasRing(String label) => tester
        .widget<FocusRing>(
          find.descendant(of: _button(label), matching: find.byType(FocusRing)),
        )
        .isShown;

    await pressKey(tester, LogicalKeyboardKey.shiftLeft);
    for (final destructive in [true, false]) {
      final reason = 'destructive: $destructive';
      await asking.ask(asking.prompt(destructive: destructive));
      expect(hasRing('Cancel'), destructive, reason: reason);
      expect(hasRing('Delete'), isFalse, reason: reason);
      // By key, as a touch would hide the ring of the next prompt.
      await pressKey(tester, LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing, reason: reason);
    }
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
