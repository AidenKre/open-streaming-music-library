import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/ui/design/text_scale_cap.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/osml_app.dart';
import '../../../helpers/page_smoke.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/page_stage.dart' show compactWindow, wideWindow;
import '../../../ui/design/print_piece.dart' show linesOf;
import '../fake_downloads_commands.dart';
import 'download_quality_samples.dart';

void main() {
  setUpAll(loadAppFonts);

  _wordTests();
  _commandTests();
  _closingTests();
  _smokeTests();
}

final _dialog = find.byType(DownloadQualityDialog);

Future<FakeDownloadQualityCommands> _show(
  WidgetTester tester,
  DownloadQualityPrompt prompt, {
  Size window = compactWindow,
}) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = window;
  addTearDown(tester.view.reset);
  final commands = FakeDownloadQualityCommands();
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: qualityFakes(prompt, commands: commands),
      child: osmlApp(.dark, const Center(child: DownloadQualityDialog())),
    ),
  );
  await tester.pump();
  return commands;
}

List<String> _wordsOf(WidgetTester tester) => [
  for (final line in linesOf(tester, _dialog)) line.text,
];

void _wordTests() {
  testWidgets('it says what the choice is for, and marks the quality that is '
      'set', (tester) async {
    for (final (prompt, purpose, press, marks) in [
      (
        approvedDefault,
        'For downloads on this device.',
        'Tap one to pick it.',
        ['IN USE'],
      ),
      (
        approvedOnce,
        'For this download only.',
        'Tap one to start it.',
        ['DEFAULT'],
      ),
    ]) {
      await _show(tester, prompt);
      final words = _wordsOf(tester);
      expect(words, containsAll(['DOWNLOAD QUALITY', purpose, press]));
      expect(words.where(const ['IN USE', 'DEFAULT'].contains), marks);
    }
  });

  testWidgets("the line of a quality has 'about' only where there is room", (
    tester,
  ) async {
    for (final (window, usage) in const [
      (compactWindow, 'AAC · 144 MB an hour'),
      (wideWindow, 'AAC · about 144 MB an hour'),
    ]) {
      await _show(tester, approvedOnce, window: window);
      expect(_wordsOf(tester).where((words) => words.contains('144')), [usage]);
    }
  });
}

void _commandTests() {
  testWidgets('a tap chooses its quality, also the default one for one '
      'download, and Cancel cancels', (tester) async {
    final commands = await _show(tester, approvedOnce);
    await tester.tap(find.text('192 kbps'));
    await tester.tap(find.text('Original'));
    await tester.tap(buttonNamed('Cancel'));
    expect(commands.calls, ['choose 192', 'choose original', 'cancel quality']);
  });
}

void _closingTests() {
  testWidgets('it keeps its words while it closes', (tester) async {
    await _show(tester, approvedOnce);
    ProviderScope.containerOf(
      tester.element(_dialog),
    ).read(downloadQualityPromptProvider.notifier).state = null;
    await tester.pump();
    expect(_wordsOf(tester), contains('For this download only.'));
  });
}

void _smokeTests() {
  testWidgets('the question holds for each purpose, at every width and size '
      'of text', (tester) async {
    await smokePage<DownloadQualityPrompt>(
      tester,
      // The panel that it opens in holds the size of the text.
      page: const OsmlTextScaleCap(child: DownloadQualityDialog()),
      states: {'default': approvedDefault, 'one download': approvedOnce},
      statusOf: null,
      moreWidths: const [320],
      overridesFor: qualityFakes,
    );
  });
}
