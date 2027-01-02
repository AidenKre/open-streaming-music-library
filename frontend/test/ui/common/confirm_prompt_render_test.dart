import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/confirm_prompt.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/common/confirm_prompt.dart';
import 'package:frontend/ui/design/dialog.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/uneven_text_scaler.dart';
import '../design/covered_page_sample.dart';
import '../design/panel_stage.dart';
import '../design/sample_pictures.dart';

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
  _largeTextRenderTests();
}

void _drop() {}

/// A prompt, and the page of a phone that it is opened from.
typedef _Scene = ({SamplePage onCompact, ConfirmPrompt prompt});

final _tracks = [
  for (final track in sampleLibrary.deleting)
    '${track.title}\n${track.album} · ${track.formattedDuration}',
].join('\n');

final _scenes = <String, _Scene>{
  'plain': (
    onCompact: albumsOnCompact,
    prompt: const ConfirmPrompt(
      title: 'Update the master file on the server?',
      body:
          'This permanently rewrites the master audio file’s tags on the '
          'backend server’s disk. If the artist or album changed, the server '
          'may move the file.',
      warning: 'The app cannot undo this.',
      confirmLabel: 'Edit file',
      onConfirm: _drop,
      onCancel: _drop,
    ),
  ),
  'destructive': (onCompact: albumOnCompact, prompt: _deletion(times: 1)),
  'long': (onCompact: albumOnCompact, prompt: _deletion(times: 12)),
};

/// The question before three tracks are deleted, which it names [times] times.
ConfirmPrompt _deletion({required int times}) => ConfirmPrompt(
  title: 'Delete 3 tracks?',
  body: List.filled(times, _tracks).join('\n'),
  warning: 'Removed from the server and from every device for good.',
  confirmLabel: 'Delete',
  destructive: true,
  onConfirm: _drop,
  onCancel: _drop,
);

void _renderTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('prompts over a page with the bar clear, in the $theme theme', (
      tester,
    ) async {
      final cover = sampleCover();
      final focus = FocusManager.instance;
      addTearDown(() => focus.highlightStrategy = .automatic);
      for (final MapEntry(key: state, value: scene) in _scenes.entries) {
        for (final (window, page) in [
          (compactWindow, scene.onCompact),
          (wideWindow, albumOnWide),
        ]) {
          // A desktop shows the focus from the start, a phone after a key.
          focus.highlightStrategy = window == wideWindow
              ? .alwaysTraditional
              : .alwaysTouch;
          await captureRenders(
            tester,
            page: 'confirm_prompt_$theme',
            state: state,
            widths: [window.width],
            height: window.height,
            textScales: const [1, 1.3],
            builder: (_) => osmlApp(
              tokens,
              SampleFrame(window: window, page: page, cover: cover),
            ),
            beforeCapture: (tester) =>
                _ask(tester, scene.prompt, reason: '$state in $window'),
          );
        }
      }
    });
  }
}

Future<void> _ask(
  WidgetTester tester,
  ConfirmPrompt prompt, {
  required String reason,
}) async {
  final frame = tester.state<PanelFrameState>(find.byType(PanelFrame));
  unawaited(
    Navigator.of(frame.context, rootNavigator: true).push(
      ConfirmPromptRoute(
        area: frame.area,
        prompt: prompt,
        onConfirm: _drop,
        onCancel: _drop,
      ),
    ),
  );
  await tester.pumpAndSettle();

  expect(tester.takeException(), isNull, reason: reason);
  expect(find.byType(Dialog), findsOneWidget, reason: reason);
}

void _largeTextRenderTests() {
  testWidgets('a question with large system text, where large letters grow '
      'less', (tester) async {
    final prompt = _scenes['destructive']!.prompt;
    final cover = sampleCover();
    await captureRenders(
      tester,
      page: 'confirm_prompt_dark',
      state: 'uneven_text',
      widths: [wideWindow.width],
      height: wideWindow.height,
      builder: (_) => MediaQuery(
        data: MediaQueryData(
          size: wideWindow,
          textScaler: const UnevenTextScaler(),
        ),
        child: osmlApp(
          OsmlTokens.dark,
          SampleFrame(window: wideWindow, page: albumOnWide, cover: cover),
        ),
      ),
      beforeCapture: (tester) async {
        await _ask(tester, prompt, reason: 'uneven text');
        final warning = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.text(prompt.warning!),
            matching: find.byType(RichText),
          ),
        );
        expect(
          warning.constraints.maxWidth,
          moreOrLessEquals(300, epsilon: 0.1),
        );
      },
    );
  });
}
