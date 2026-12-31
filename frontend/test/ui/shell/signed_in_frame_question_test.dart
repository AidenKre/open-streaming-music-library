import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/ui/design/dialog.dart' as osml;
import 'package:frontend/ui/design/toast.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:frontend/ui/widgets/full_player.dart';

import '../../features/player/view/player_stage.dart';
import '../../helpers/frame_parts.dart';
import '../../helpers/pump_app.dart';
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// What can be reached while the app asks a question.
void main() {
  _stage = SignedInStage();
  _playerTests();
  _qualityTests();
  _coveredFrameTests();
  _toastTests();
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
    find.descendant(of: playerSection, matching: part);

void _playerTests() {
  for (final size in [phoneWindow, desktopWindow]) {
    testWidgets('at ${size.width} px the mini player pauses and skips under a '
        'question, and a tap on it cancels the question once and opens the '
        'player', (tester) async {
      await _stage.show(tester, size: size);
      await _stage.play(tester);
      final answers = await _ask(tester);

      await tester.tap(playerButton('Play'));
      await tester.tap(playerButton('Next track'));
      await tester.pumpAndSettle();
      expect(_stage.harness.audio.transport, ['toggle', 'next']);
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

void _qualityTests() {
  for (final size in [phoneWindow, desktopWindow]) {
    testWidgets('at ${size.width} px the player pauses and skips under the '
        'question for a quality of downloads, and a tap on it cancels the '
        'question and opens the player', (tester) async {
      await _stage.show(tester, size: size);
      await _stage.play(tester);
      final answers = <QualityAnswer>[];
      unawaited(
        scopeOf(tester)
            .read(downloadQualityCommandsProvider)
            .askQuality(const SetDefaultQuality())
            .then(answers.add),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getRect(_question).bottom,
        lessThan(topOfFrameBottom(tester)),
      );

      await tester.tap(playerButton('Play'));
      await tester.tap(playerButton('Next track'));
      await tester.pumpAndSettle();
      expect(_stage.harness.audio.transport, ['toggle', 'next']);
      expect(_question, findsOneWidget);
      expect(answers, isEmpty);

      await tester.tap(_inPlayer(find.text('Kept Song')));
      await tester.pumpAndSettle();
      expect(answers, [QualityAnswer.cancelled]);
      expect(find.byType(FullPlayer), findsOneWidget);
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
    final onPlayer = tester.getCenter(playerButton('Next track'));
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
    expect(_stage.harness.audio.transport, ['next']);
    await teardownTree(tester);
  });
}

void _toastTests() {
  testWidgets('a toast stands above the player and the tabs, and further down '
      'by their height while a page covers them', (tester) async {
    await _stage.show(tester, size: phoneWindow);
    await _stage.play(tester);
    final barsHeight = phoneWindow.height - topOfFrameBottom(tester);
    expect(barsHeight, greaterThan(0));
    double toastBottom() => tester.getRect(find.byType(Toast)).bottom;

    effectsOf(tester).showToast(const ToastMessage('Saved'));
    await drawMotion(tester);
    final aboveBars = toastBottom();

    effectsOf(tester).open(const OpenSettings());
    await drawMotion(tester);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(toastBottom(), aboveBars + barsHeight);

    await tester.binding.handlePopRoute();
    await tester.pump(); // the page leaves just after Back is answered
    await drawMotion(tester);
    expect(find.byType(SettingsPage), findsNothing);
    expect(toastBottom(), aboveBars);
    await teardownTree(tester);
  });
}
