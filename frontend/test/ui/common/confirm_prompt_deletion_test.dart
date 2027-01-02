// The question that lists what a reset deletes, as approved: its name at the
// left, the list as rows, and its buttons without a dotted line above them.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/ui/common/confirm_prompt.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/dotted_line.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

const _lead = 'This deletes, on this device only:';
const _long = 'caches, the queue and playback state of every one of the pages';
const _losses = 'These will be lost:\n2 unsent uploads';
const _note = 'The list of servers stays on this device.';

Finder _button(String label) =>
    find.byWidgetPredicate((it) => it is Button && it.label == label);

/// Asks the question in [window]; its answers are added to the list it gives.
Future<List<String>> _ask(
  WidgetTester tester,
  Size window, {
  String body = _losses,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = window;
  addTearDown(tester.view.reset);
  final answers = <String>[];
  await tester.pumpWidget(osmlApp(OsmlTokens.dark, const SizedBox.expand()));
  unawaited(
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(
          ConfirmPromptRoute(
            area: PanelArea(),
            prompt: ConfirmPrompt(
              title: 'Reset and disconnect?',
              body: body,
              deletes: const (lead: _lead, rows: ['one', _long], note: _note),
              confirmLabel: 'Reset and disconnect',
              destructive: true,
              onConfirm: () {},
              onCancel: () {},
            ),
            onConfirm: () => answers.add('confirm'),
            onCancel: () => answers.add('cancel'),
          ),
        ),
  );
  await tester.pumpAndSettle();
  return answers;
}

Color? _inkOf(WidgetTester tester, String text) =>
    tester.widget<Text>(find.text(text)).style!.color;

void main() {
  setUpAll(loadAppFonts);

  for (final window in [_phone, _desktop]) {
    testWidgets('at ${window.width} the name, the lead, the rows, what is lost '
        'and the note stand at the left, one below the other', (tester) async {
      await _ask(tester, window);

      final left = tester.getTopLeft(find.text(_lead)).dx;
      expect(tester.getTopLeft(find.byType(Display)).dx, closeTo(left, 1));
      expect(tester.getTopLeft(find.text(_losses)).dx, closeTo(left, 1));
      expect(tester.getTopLeft(find.text(_note)).dx, closeTo(left, 1));
      expect(find.byType(DottedLine), findsNothing);
      final tops = [
        for (final text in [_lead, 'one', _long, _losses, _note])
          tester.getTopLeft(find.text(text)).dy,
      ];
      expect(tops, orderedEquals([...tops]..sort()));
      expect(
        tester.getTopLeft(find.text('one')).dx,
        tester.getTopLeft(find.text(_long)).dx,
      );
      expect(tester.getTopLeft(find.text('one')).dx, greaterThan(left + 16));
    });
  }

  testWidgets('the lead is strong in the error ink, what is lost in the text '
      'ink, and the note quiet', (tester) async {
    await _ask(tester, _phone);

    expect(_inkOf(tester, _lead), OsmlTokens.dark.color(.error));
    expect(_inkOf(tester, _losses), OsmlTokens.dark.color(.text));
    expect(_inkOf(tester, _note), OsmlTokens.dark.color(.textMuted));
  });

  testWidgets('with nothing to lose the note follows the rows', (tester) async {
    await _ask(tester, _phone, body: '');

    expect(find.text(''), findsNothing);
    expect(find.text(_note), findsOneWidget);
  });

  testWidgets('on a phone the confirm stands above Cancel, both outlined', (
    tester,
  ) async {
    await _ask(tester, _phone);

    final confirm = tester.getRect(_button('Reset and disconnect'));
    final cancel = tester.getRect(_button('Cancel'));
    expect(cancel.top, greaterThanOrEqualTo(confirm.bottom));
    expect(cancel.width, confirm.width);
    expect(tester.widget<Button>(_button('Cancel')).kind, ButtonKind.outlined);
    expect(tester.getRect(find.byType(Dialog)).width, 370);
  });

  testWidgets('wide, Cancel stands left of the confirm at the right of a sheet '
      '540 wide', (tester) async {
    await _ask(tester, _desktop);

    final confirm = tester.getRect(_button('Reset and disconnect'));
    final cancel = tester.getRect(_button('Cancel'));
    final sheet = tester.getRect(find.byType(Dialog));
    expect(sheet.width, 540);
    expect(cancel.right, lessThan(confirm.left));
    expect(cancel.center.dy, confirm.center.dy);
    expect(sheet.right - confirm.right, closeTo(36, 1));
    expect(cancel.left - sheet.left, greaterThan(100));
  });

  testWidgets('Enter cancels in a question just opened', (tester) async {
    final answers = await _ask(tester, _desktop);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(answers, ['cancel']);
  });
}
