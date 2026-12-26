import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/services/library_actions.dart';

import '../../helpers/fake_library_actions.dart';
import '../design/buttons.dart' show buttonNamed;
import '../design/panel_stage.dart' show cancels, goBack;
import 'app_root_stage.dart';

const _once = DownloadInQuality(AlbumScope(artistId: 4, albumId: 9));
const _name = 'Download quality';

/// The question for a quality of downloads over the app.
void main() {
  _closingTests();
  _choiceTests();
  _nextQuestionTests();
  _askedAgainTests();
  _destinationTests();
}

/// The app root over recorded library actions, and the answers of the
/// questions in the order in which they came.
class _Asking {
  _Asking(WidgetTester tester) {
    stage = RootStage(
      tester,
      overrides: [libraryActionsProvider.overrideWithValue(actions)],
    );
  }

  late final RootStage stage;
  final actions = FakeLibraryActions();
  final answers = <QualityAnswer>[];

  DownloadQualityPrompt? get prompt =>
      stage.container.read(downloadQualityPromptProvider);

  void ask(QualityPurpose purpose) => unawaited(
    stage.container
        .read(downloadQualityCommandsProvider)
        .askQuality(purpose)
        .then(answers.add),
  );

  Future<void> open(QualityPurpose purpose) {
    ask(purpose);
    return stage.settle();
  }
}

void _closingTests() {
  final ways = {
    ...cancels,
    'its Cancel': (WidgetTester tester) => tester.tap(buttonNamed('Cancel')),
  };
  for (final MapEntry(key: way, value: close) in ways.entries) {
    testWidgets('$way cancels the question for a quality once, and downloads '
        'nothing', (tester) async {
      final asking = _Asking(tester)..stage.frame = 'north';
      await asking.stage.show();
      await asking.open(_once);
      expect(asking.stage.question, _name);

      await close(tester);
      await asking.stage.settle();

      expect(asking.answers, [QualityAnswer.cancelled]);
      expect(asking.stage.question, isNull);
      expect(asking.prompt, isNull);
      expect(asking.actions.calls, isEmpty);
    });
  }
}

void _choiceTests() {
  testWidgets('a tap on a quality closes the question and starts the download, '
      'which one toast tells', (tester) async {
    final asking = _Asking(tester)..stage.frame = 'north';
    await asking.stage.show();
    await asking.open(_once);

    await tester.tap(find.text('256 kbps'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(asking.stage.question, isNull);
    expect(asking.answers, [QualityAnswer.done]);
    expect(asking.actions.calls, ['downloadAtQuality album(4,9) 256']);
    expect(asking.stage.toast, 'Downloads queued.');
  });
}

void _nextQuestionTests() {
  testWidgets('a question that takes the place of another is answered itself, '
      'and the keyboard chooses in it', (tester) async {
    final asking = _Asking(tester)..stage.frame = 'north';
    await asking.stage.show();
    await asking.open(_once);
    expect(find.text('For this download only.'), findsOneWidget);

    await asking.open(const SetDefaultQuality());
    expect(asking.answers, [QualityAnswer.cancelled]);
    expect(find.text('For downloads on this device.'), findsOneWidget);
    expect(find.text('For this download only.'), findsNothing);

    await asking.open(_once);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(asking.actions.calls, ['downloadAtQuality album(4,9) 320']);
  });

  testWidgets('a question asked before the app root is mounted, and one asked '
      'as the last is answered, are on screen', (tester) async {
    final asking = _Asking(tester)..stage.frame = 'north';
    asking.ask(_once);
    await asking.stage.show();
    expect(asking.stage.question, _name);

    final commands = asking.stage.container.read(
      downloadQualityCommandsProvider,
    )..cancelQuality();
    asking.ask(_once);
    await asking.stage.settle();
    expect(asking.stage.question, _name);
    expect(asking.prompt?.purpose, _once);

    commands.cancelQuality();
    await asking.stage.settle();
    expect(asking.stage.question, isNull);
    await goBack(tester);
    expect(asking.answers, hasLength(2));
  });
}

void _askedAgainTests() {
  testWidgets('a caller that asks again as soon as it is answered has its '
      'next question on screen', (tester) async {
    final asking = _Asking(tester)..stage.frame = 'north';
    await asking.stage.show();
    final commands = asking.stage.container.read(
      downloadQualityCommandsProvider,
    );
    final next = commands
        .askQuality(_once)
        .then((_) => commands.askQuality(const SetDefaultQuality()));
    unawaited(next.then(asking.answers.add));
    await asking.stage.settle();

    commands.cancelQuality();
    await asking.stage.settle();
    expect(asking.prompt?.purpose, const SetDefaultQuality());
    expect(asking.stage.question, _name);
    expect(find.text('For downloads on this device.'), findsOneWidget);
    expect(asking.answers, isEmpty);

    commands.cancelQuality();
    await asking.stage.settle();
    expect(asking.answers, [QualityAnswer.cancelled]);
    expect(asking.stage.question, isNull);
  });
}

void _destinationTests() {
  testWidgets('a page that opens cancels the question first, and a link leaves '
      'it open', (tester) async {
    final asking = _Asking(tester)..stage.frame = 'north';
    await asking.stage.show();
    await asking.open(_once);

    asking.stage.effects.open(externalLink);
    await asking.stage.settle();
    expect(asking.stage.question, _name);

    DownloadQualityPrompt? whileOpening;
    asking.stage
      ..whileOpening = ((_) => whileOpening = asking.prompt)
      ..effects.open(albumNo(1));
    await asking.stage.settle();
    expect(asking.stage.opened, hasLength(2));
    expect(whileOpening, isNull);
    expect(asking.answers, [QualityAnswer.cancelled]);
    expect(asking.stage.question, isNull);
  });
}
