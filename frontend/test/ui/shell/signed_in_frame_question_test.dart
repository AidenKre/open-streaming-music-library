import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/dialog.dart' as osml;
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/widgets/full_player.dart';
import 'package:frontend/ui/widgets/mini_player.dart';

import '../../helpers/pump_app.dart';
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// What can be reached while the app asks a question.
void main() {
  _stage = SignedInStage();
  _playerTests();
  _coveredFrameTests();
}

final _question = find.byType(osml.Dialog);

/// Asks a question. The list gets its answers.
Future<List<String>> _ask(WidgetTester tester) async {
  final answers = <String>[];
  scopeOf(tester)
      .read(promptCommandsProvider)
      .publish(
        ConfirmPrompt(
          title: 'Delete?',
          body: 'It is gone for good.',
          confirmLabel: 'Delete',
          onConfirm: () => answers.add('confirmed'),
          onCancel: () => answers.add('cancelled'),
        ),
      );
  await tester.pumpAndSettle();
  expect(_question, findsOneWidget);
  return answers;
}

Finder _inPlayer(Finder part) =>
    find.descendant(of: find.byType(MiniPlayer), matching: part);

void _playerTests() {
  for (final size in [phoneWindow, desktopWindow]) {
    testWidgets('at ${size.width} px the mini player pauses and skips under a '
        'question, and a tap on it cancels the question once and opens the '
        'player', (tester) async {
      await _stage.show(tester, size: size);
      await _stage.play(tester);
      final answers = await _ask(tester);

      await tester.tap(_inPlayer(find.byIcon(Icons.play_arrow)));
      await tester.tap(_inPlayer(find.byIcon(Icons.skip_next)));
      await tester.pumpAndSettle();
      expect(_stage.player.calls, ['toggle', 'next']);
      expect(_question, findsOneWidget);
      expect(answers, isEmpty);

      await tester.tap(_inPlayer(find.text('Kept Song')));
      await tester.pumpAndSettle();
      expect(answers, ['cancelled']);
      expect(_question, findsNothing);
      expect(find.byType(FullPlayer), findsOneWidget);
      expect(navigationStateOf(tester).tab, ShellTab.home);
      await teardownTree(tester);
    });
  }
}

void _coveredFrameTests() {
  testWidgets('a question over a page above the frame leaves nothing of that '
      'page free where the bars are below it, and back on the frame the bars '
      'are free again', (tester) async {
    await _stage.show(tester);
    await _stage.play(tester);
    final onPlayer = tester.getCenter(_inPlayer(find.byIcon(Icons.skip_next)));
    var presses = 0;
    SessionHost.push(
      tester.element(find.byType(HomePage)),
      Scaffold(
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => presses++,
          child: const SizedBox.expand(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tapAt(onPlayer);
    expect(presses, 1);

    final answers = await _ask(tester);
    await tester.tapAt(onPlayer);
    await tester.pumpAndSettle();
    expect(presses, 1);
    expect(answers, ['cancelled'], reason: 'it was a tap beside the question');

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(HomePage), findsOneWidget);
    await _ask(tester);
    await tester.tapAt(onPlayer);
    await tester.pumpAndSettle();
    expect(_question, findsOneWidget);
    expect(_stage.player.calls, ['next']);
    await teardownTree(tester);
  });
}
