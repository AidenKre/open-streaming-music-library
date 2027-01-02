import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/toast.dart';
import 'package:frontend/ui/design/tokens.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_fonts.dart';
import '../design/buttons.dart' show buttonNamed;
import '../design/panel_stage.dart' show compactBar, compactWindow, goBack;
import '../design/print_piece.dart' show linesOf;
import '../design/toast_stage.dart' show letPass;
import 'app_frame_stage.dart' show setWindow;
import 'app_root_stage.dart';

final _toast = find.byType(Toast);

void main() {
  setUpAll(loadAppFonts);

  _actionTests();
  _lineTests();
  _placeTests();
  _overPanelTests();
  _nextToastTests();
  _lateTimerTests();
}

void _actionTests() {
  testWidgets('without any page the button of a toast runs its action once and '
      'takes the toast away, and a toast that the action shows stays', (
    tester,
  ) async {
    final stage = RootStage(tester);
    await stage.show();
    void undo() => stage.heard.add('undone');
    void undoAndTell() {
      undo();
      stage.effects.showToast(const ToastMessage('It is back.'));
    }

    for (final (action, next) in [(undo, null), (undoAndTell, 'It is back.')]) {
      stage.effects.showToast(
        ToastMessage(
          'Queue cleared.',
          action: ToastAction(.undo, onPressed: action),
        ),
      );
      await stage.settle();
      expect(stage.toast, 'Queue cleared.');

      await tester.tap(buttonNamed('Undo'));
      await stage.settle();

      expect(stage.heard.where((entry) => entry == 'undone'), hasLength(1));
      expect(stage.toast, next);
      stage.heard.clear();
    }
  });

  testWidgets('the button that undoes is drawn with its sign, and the one that '
      'tries again with its words alone', (tester) async {
    final stage = RootStage(tester);
    await stage.show();

    for (final (kind, label, signs) in const [
      (ToastActionKind.undo, 'Undo', [OsmlSign.undo]),
      (ToastActionKind.tryAgain, 'Try again', <OsmlSign>[]),
      (ToastActionKind.openDeletionHistory, 'Deletion history', <OsmlSign>[]),
    ]) {
      stage.effects.showToast(
        ToastMessage(
          'It is done.',
          action: ToastAction(kind, onPressed: () {}),
        ),
      );
      await stage.settle();

      final drawn = find.descendant(
        of: buttonNamed(label),
        matching: find.byType(Sign),
      );
      expect(buttonNamed(label), findsOneWidget);
      expect(tester.widgetList<Sign>(drawn).map((sign) => sign.sign), signs);
    }
  });
}

void _lineTests() {
  testWidgets('the detail of a message is the second line of its toast, and '
      'without one the toast has one line', (tester) async {
    final stage = RootStage(tester);
    await stage.show();

    stage.effects.showToast(const ToastMessage('Queue cleared.'));
    await stage.settle();
    expect(linesOf(tester, _toast).map((line) => line.text), [
      'Queue cleared.',
    ]);
    expect(tester.getSize(_toast).height, closeTo(58, 0.1));

    stage.effects.showToast(
      const ToastMessage('Queue cleared.', detail: '5 added tracks.'),
    );
    await stage.settle();
    final lines = linesOf(tester, _toast);
    expect(lines.map((line) => line.text), [
      'Queue cleared.',
      '5 added tracks.',
    ]);
    expect(lines.last.rect.top, greaterThan(lines.first.rect.center.dy));
  });
}

void _placeTests() {
  Matcher above(double inset) =>
      closeTo(compactWindow.height - inset - 26, 0.1);

  testWidgets('the lower edge of a toast stands above what the frame takes of '
      'the bottom, and follows it', (tester) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    stage.effects.showToast(const ToastMessage('Queue cleared.'));
    await stage.settle();
    expect(tester.getRect(_toast).bottom, above(0));

    stage.bottomHeight = 160;
    await stage.settle();
    expect(tester.getRect(_toast).bottom, above(160));

    stage.frame = null;
    await stage.settle();
    expect(tester.getRect(_toast).bottom, above(0));
  });

  testWidgets('a toast stands above the safe area and the on-screen keyboard, '
      'which are not added to what the frame takes, and in landscape between '
      'the safe areas at the sides', (tester) async {
    const safeArea = EdgeInsets.only(bottom: 34);
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    stage.effects.showToast(const ToastMessage('Queue cleared.'));

    for (final (frame, keyboard, inset) in const [
      (0.0, 0.0, 34.0),
      (160.0, 0.0, 160.0),
      (0.0, 300.0, 300.0),
    ]) {
      setWindow(tester, compactWindow, safeArea: safeArea, keyboard: keyboard);
      stage.bottomHeight = frame;
      await stage.settle();
      expect(
        tester.getRect(_toast).bottom,
        above(inset),
        reason: 'frame $frame, keyboard $keyboard',
      );
    }

    stage.bottomHeight = 0;
    setWindow(
      tester,
      const Size(812, 375),
      safeArea: const EdgeInsets.only(left: 50, right: 30, bottom: 21),
    );
    await stage.settle();
    final toast = tester.getRect(_toast);
    expect(toast.left, closeTo(50 + 10, 0.1));
    expect(toast.right, closeTo(812 - 30 - 10, 0.1));
    expect(toast.bottom, closeTo(375 - 21 - 26, 0.1));
  });

  testWidgets('a toast in a wide window stands where the approved album page '
      'has it, over the list at the right', (tester) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    setWindow(tester, const Size(1280, 800));
    stage.bottomHeight = 62;
    stage.effects.showToast(const ToastMessage('Queue cleared.'));
    await stage.settle();

    final toast = tester.getRect(_toast);
    expect(toast.left, closeTo(468, 0.1));
    expect(toast.right, closeTo(1222, 0.1));
    expect(toast.bottom, closeTo(708, 0.1));
  });

  testWidgets('beside a toast a press reaches the page', (tester) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    stage.bottomHeight = 112;
    stage.effects.showToast(const ToastMessage('Queue cleared.'));
    await stage.settle();

    expect(stage.toast, 'Queue cleared.');
    expect(stage.canPress('page'), isTrue);
    expect(stage.canPress('pause'), isTrue);
  });
}

void _overPanelTests() {
  final onTop = _toast.hitTestable();

  testWidgets('a toast lies above an open question, whichever came first, and '
      'above a sheet, and its button works there', (tester) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    stage.bottomHeight = compactBar.bar;
    void undo() => stage.heard.add('undone');
    void tell() => stage.effects.showToast(
      ToastMessage(
        'Queue cleared.',
        action: ToastAction(.undo, onPressed: undo),
      ),
    );
    void ask() => stage.prompts.publish(stage.prompt('Delete?'));

    for (final steps in [
      [ask, tell],
      [tell, ask],
    ]) {
      for (final step in steps) {
        step();
        await stage.settle();
      }
      expect(onTop, findsOneWidget);
      expect(stage.canPress('page'), isFalse);

      await tester.tap(buttonNamed('Undo'));
      await stage.settle();
      expect(stage.heard.where((entry) => entry == 'undone'), hasLength(1));
      expect(stage.toast, isNull);
      expect(stage.question, 'Delete?');
      await goBack(tester);
      stage.heard.clear();
    }

    await stage.openSessionSheet();
    tell();
    await stage.settle();
    expect(onTop, findsOneWidget);
  });

  testWidgets('a toast that outlives the question it lay above follows the '
      'theme, and the Tab key reaches its button from the page', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    stage.bottomHeight = compactBar.bar;
    stage.prompts.publish(stage.prompt('Delete?'));
    await stage.settle();
    stage.effects.showToast(
      ToastMessage('Saved.', action: ToastAction(.undo, onPressed: () {})),
    );
    await stage.settle();
    expect(onTop, findsOneWidget);
    await goBack(tester);

    await stage.container
        .read(settingsProvider.notifier)
        .set(Setting.theme, AppThemeChoice.light);
    await stage.settle();
    expect(tester.element(_toast).osml, OsmlTokens.light);

    bool isReached() => Focus.of(
      tester.element(
        find.descendant(of: buttonNamed('Undo'), matching: find.byType(Sign)),
      ),
    ).hasPrimaryFocus;
    for (var i = 0; i < 6 && !isReached(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(isReached(), isTrue);
  });
}

void _nextToastTests() {
  testWidgets('a message that comes again while its toast is shown has the '
      'whole time once more, and then the toast goes', (tester) async {
    final stage = RootStage(tester);
    await stage.show();
    stage.effects.showToast(const ToastMessage('Saved.'));
    await stage.settle();
    await letPass(tester, 3000);

    stage.effects.showToast(const ToastMessage('Saved.'));
    await stage.settle();
    await letPass(tester, 3000);
    expect(stage.toast, 'Saved.');

    await letPass(tester, 1100);
    expect(stage.toast, isNull);
  });
}

void _lateTimerTests() {
  testWidgets('a toast whose time ends after the next message has come, and '
      'before that is drawn, does not take the new one away', (tester) async {
    final stage = RootStage(tester);
    await stage.show();
    stage.effects.showToast(const ToastMessage('Queue cleared.'));
    await tester.idle();
    await tester.pump();
    await letPass(tester, 3900);
    expect(stage.toast, 'Queue cleared.');

    stage.effects.showToast(const ToastMessage('Saved.'));
    await tester.idle();
    // Time passes without a frame.
    await tester.binding.delayed(const Duration(milliseconds: 100));
    await tester.pump();
    expect(stage.toast, 'Saved.');

    await letPass(tester, 3900);
    expect(stage.toast, 'Saved.');
    await letPass(tester, 100);
    expect(stage.toast, isNull);
  });
}
