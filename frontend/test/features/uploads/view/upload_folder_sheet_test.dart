import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/uploads/uploads_viewmodel.dart';
import 'package:frontend/ui/design/sheet.dart';
import 'package:frontend/ui/design/sign.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'uploads_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _contentTests();
  _answerTests();
  _dismissTests();
}

const _other =
    "This isn't the folder this upload was added from. Uploading it starts a "
    'new upload, and the waiting upload stays as it is.';

const _unread = "1 folder couldn't be read in full, so not all are included.";

FolderQuestion _question({String? anotherFolderText}) => FolderQuestion(
  foundText: '7 audio files (173 MB) in New Music',
  leftOutLines: const [
    (text: _unread, isProblem: true),
    (text: '3 other files ignored', isProblem: false),
  ],
  anotherFolderText: anotherFolderText,
);

Finder _inSheet(Finder what) =>
    find.descendant(of: find.byType(Sheet), matching: what);

Finder _said(String text) => _inSheet(find.text(text));

/// Shows the page and then [question] over it.
Future<UploadsStage> _ask(
  WidgetTester tester, {
  FolderQuestion? question,
  double width = 390,
}) async {
  final stage = UploadsStage();
  await stage.show(tester, width: width);
  expect(find.byType(Sheet), findsNothing);
  await stage.change(
    tester,
    stage.adding,
    addingState(question: question ?? _question()),
  );
  await tester.pumpAndSettle();
  return stage;
}

void _contentTests() {
  testWidgets('the question names what was found and all that is left out, '
      'and marks only what could not be read', (tester) async {
    await _ask(tester, width: 1280);
    final sheet = tester.widget<Sheet>(find.byType(Sheet));
    expect(sheet.name, '7 audio files (173 MB) in New Music');
    expect(sheet.width, SheetWidth.medium);
    expect(_said(_unread), findsOneWidget);
    expect(_said('3 other files ignored'), findsOneWidget);
    expect(_said('Import without review'), findsOneWidget);
    expect(_said(_other), findsNothing);
    expect(_inSheet(find.byType(Sign)), findsOneWidget);
    expect(
      tester.getCenter(_inSheet(find.byType(Sign))).dy,
      closeTo(tester.getCenter(_said(_unread)).dy, 12),
    );
    expect(_inSheet(buttonNamed('Upload')), findsOneWidget);
    expect(buttonNamed('Upload as new'), findsNothing);
  });

  testWidgets('another folder than the waiting upload needs says so and is '
      'uploaded as new', (tester) async {
    final stage = await _ask(
      tester,
      question: _question(anotherFolderText: _other),
    );
    expect(_said(_other), findsOneWidget);
    expect(buttonNamed('Upload'), findsNothing);
    await tester.tap(buttonNamed('Upload as new'));
    expect(stage.commands.calls, ['upload the folder']);
  });

  testWidgets('a question that waited while the page was away is asked when '
      'the page is shown', (tester) async {
    final stage = UploadsStage(adding: addingState(question: _question()));
    await stage.show(tester);
    await tester.pumpAndSettle();
    expect(find.byType(Sheet), findsOneWidget);
    expect(stage.commands.calls, isEmpty);
  });
}

void _answerTests() {
  testWidgets('nothing is sent until Upload is pressed, and each button and '
      'the switch send their own command', (tester) async {
    final stage = await _ask(tester);
    expect(stage.commands.calls, isEmpty);

    await tester.tap(_inSheet(find.bySemanticsLabel('Import without review')));
    expect(stage.commands.calls, ['import without review: true']);

    stage.commands.calls.clear();
    await tester.tap(_inSheet(buttonNamed('Cancel')));
    await tester.tap(_inSheet(buttonNamed('Upload')));
    expect(stage.commands.calls, ['cancel the folder', 'upload the folder']);
  });

  testWidgets('it closes with the question and then sends nothing', (
    tester,
  ) async {
    final stage = await _ask(tester);
    await stage.change(tester, stage.adding, addingState());
    await tester.pumpAndSettle();
    expect(find.byType(Sheet), findsNothing);
    expect(stage.commands.calls, isEmpty);
  });
}

void _dismissTests() {
  for (final (way, dismiss) in <(String, Future<void> Function(WidgetTester))>[
    ('back', (tester) async => await tester.binding.handlePopRoute()),
    ('escape', (tester) => tester.sendKeyEvent(LogicalKeyboardKey.escape)),
    ('a tap beside it', (tester) => tester.tapAt(const Offset(4, 4))),
  ]) {
    testWidgets('$way is Cancel', (tester) async {
      final stage = await _ask(tester);
      await dismiss(tester);
      await tester.pumpAndSettle();
      expect(find.byType(Sheet), findsNothing);
      expect(stage.commands.calls, ['cancel the folder']);
    });
  }
}
