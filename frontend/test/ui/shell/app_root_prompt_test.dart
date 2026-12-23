import 'package:flutter_test/flutter_test.dart';

import '../design/buttons.dart' show buttonNamed;
import '../design/panel_stage.dart' show goBack, onScrim;
import 'app_root_stage.dart';

void main() {
  _answerTests();
  _nextQuestionTests();
  _placeTests();
}

void _answerTests() {
  final ways =
      <String, (Future<void> Function(WidgetTester, RootStage), String)>{
        'its confirm button': (
          (tester, _) => tester.tap(buttonNamed('Go on')),
          'confirmed Delete?',
        ),
        'its cancel button': (
          (tester, _) => tester.tap(buttonNamed('Cancel')),
          'cancelled Delete?',
        ),
        'back': ((tester, _) => goBack(tester), 'cancelled Delete?'),
        'a press on the scrim': (
          (tester, _) => tester.tapAt(onScrim),
          'cancelled Delete?',
        ),
        'its view model': (
          (_, stage) async => stage.prompts.cancel(stage.activePrompt!),
          'cancelled Delete?',
        ),
      };
  for (final MapEntry(key: way, value: (answer, heard)) in ways.entries) {
    testWidgets('a question is answered once by $way, and closes', (
      tester,
    ) async {
      final stage = RootStage(tester)..frame = 'north';
      await stage.show();
      stage.prompts.publish(stage.prompt('Delete?'));
      await stage.settle();
      expect(stage.question, 'Delete?');

      await answer(tester, stage);
      await stage.settle();

      expect(stage.heard, [heard]);
      expect(stage.question, isNull);
      expect(stage.activePrompt, isNull);
    });
  }
}

void _nextQuestionTests() {
  testWidgets('a question that replaces another cancels it once, and stays '
      'until it is answered itself', (tester) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    stage.prompts.publish(stage.prompt('Delete?'));
    await stage.settle();

    stage.prompts.publish(stage.prompt('Sign out?'));
    await stage.settle();
    expect(stage.heard, ['cancelled Delete?']);
    expect(stage.question, 'Sign out?');

    await tester.tap(buttonNamed('Go on'));
    await stage.settle();
    expect(stage.heard, ['cancelled Delete?', 'confirmed Sign out?']);
    expect(stage.question, isNull);
  });

  testWidgets('an answer may ask the next question, which stays until it is '
      'answered itself', (tester) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    final next = stage.prompt('And the files?');
    stage.prompts.publish(
      stage.prompt('Delete?', whenConfirmed: () => stage.prompts.publish(next)),
    );
    await stage.settle();

    await tester.tap(buttonNamed('Go on'));
    await stage.settle();
    expect(stage.heard, ['confirmed Delete?']);
    expect(stage.question, 'And the files?');

    await goBack(tester);
    expect(stage.heard, ['confirmed Delete?', 'cancelled And the files?']);
    expect(stage.question, isNull);
  });
}

void _placeTests() {
  testWidgets('a question asked before the app root is mounted is on screen '
      'when it is, also without a frame', (tester) async {
    final stage = RootStage(tester);
    stage.prompts.publish(stage.prompt('Replace the server?'));

    await stage.show();
    expect(stage.question, 'Replace the server?');

    await tester.tap(buttonNamed('Go on'));
    await stage.settle();
    expect(stage.heard, ['confirmed Replace the server?']);
  });

  testWidgets('a question lies above an open sheet of the session, and back '
      'closes only the question', (tester) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    await stage.openSessionSheet();
    expect(stage.canPress('sheet'), isTrue);

    stage.prompts.publish(stage.prompt('Delete?'));
    await stage.settle();
    expect(stage.question, 'Delete?');
    expect(stage.canPress('sheet'), isFalse);

    await goBack(tester);
    expect(stage.heard, ['cancelled Delete?']);
    expect(stage.question, isNull);
    expect(stage.canPress('sheet'), isTrue);
  });

  testWidgets('under a question pause and skip in the bar of the frame work, '
      'and it stays', (tester) async {
    final stage = RootStage(tester)..frame = 'north';
    await stage.show();
    stage.prompts.publish(stage.prompt('Delete?'));
    await stage.settle();

    await stage.press('pause');
    await stage.press('skip');

    expect(stage.heard, ['pause: tap', 'skip: tap']);
    expect(stage.question, 'Delete?');
  });
}
