import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/ui/design/dialog.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'uploads_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _numberTests();
  _answerTests();
}

const _question = CancelRunQuestion(
  title: 'Cancel this upload?',
  text: '3 files will not be uploaded. 2 files are kept.',
  confirmLabel: 'Cancel upload',
  closeLabel: 'Keep uploading',
);

Finder _inDialog(String text) =>
    find.descendant(of: find.byType(Dialog), matching: find.text(text));

/// Shows the page and then [_question] over it.
Future<UploadsStage> _ask(WidgetTester tester) async {
  final stage = UploadsStage();
  await stage.show(tester);
  expect(find.byType(Dialog), findsNothing);
  await stage.change(tester, stage.runs, runsState(_question));
  await tester.pumpAndSettle();
  return stage;
}

void _numberTests() {
  testWidgets('the question whether to cancel an upload follows its numbers, '
      'and closes with it', (tester) async {
    final stage = await _ask(tester);
    expect(tester.widget<Dialog>(find.byType(Dialog)).name, _question.title);
    expect(_inDialog(_question.text), findsOneWidget);

    const fewer = '2 files will not be uploaded. 3 files are kept.';
    await stage.change(
      tester,
      stage.runs,
      runsState(
        const CancelRunQuestion(
          title: 'Cancel this upload?',
          text: fewer,
          confirmLabel: 'Cancel upload',
          closeLabel: 'Keep uploading',
        ),
      ),
    );
    expect(find.byType(Dialog), findsOneWidget);
    expect(_inDialog(fewer), findsOneWidget);
    expect(_inDialog(_question.text), findsNothing);

    await stage.change(tester, stage.runs, runsState());
    await tester.pump(const Duration(milliseconds: 40));
    expect(_inDialog(fewer), findsOneWidget, reason: 'while it closes');
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(stage.commands.calls, isEmpty);
  });

  testWidgets('with nothing left to cancel the question can only be closed', (
    tester,
  ) async {
    final stage = await _ask(tester);
    await stage.change(
      tester,
      stage.runs,
      runsState(
        const CancelRunQuestion(
          title: 'Cancel this upload?',
          text: 'Nothing is left to cancel.',
          confirmLabel: null,
          closeLabel: 'Close',
        ),
      ),
    );
    expect(buttonNamed('Cancel upload'), findsNothing);
    await tester.tap(buttonNamed('Close'));
    expect(stage.commands.calls, ['close the question']);
  });
}

void _answerTests() {
  testWidgets('each button of the question gives its own answer, and the way '
      'back closes it', (tester) async {
    final stage = await _ask(tester);
    await tester.tap(buttonNamed('Cancel upload'));
    expect(stage.commands.calls, ['confirm the cancel']);

    stage.commands.calls.clear();
    await tester.tap(buttonNamed('Keep uploading'));
    expect(stage.commands.calls, ['close the question']);

    stage.commands.calls.clear();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(stage.commands.calls, ['close the question']);

    stage.commands.calls.clear();
    await stage.change(tester, stage.runs, runsState());
    await stage.change(tester, stage.runs, runsState(_question));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(stage.commands.calls, ['close the question']);
  });
}
