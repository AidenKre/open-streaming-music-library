import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/dialog.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import 'covered_page_sample.dart';
import 'dialog_sample.dart';
import 'panel_stage.dart';
import 'sample_pictures.dart';

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
}

/// A dialog, and the page of a phone that it is opened from.
typedef _Scene = ({
  SamplePage onCompact,
  Widget Function(ui.Image cover) dialog,
});

final _scenes = <String, _Scene>{
  'short': (onCompact: albumsOnCompact, dialog: (_) => masterFileDialog()),
  'tall': (onCompact: settingsOnCompact, dialog: convertDialog),
  'scrolling': (
    onCompact: albumOnCompact,
    dialog: (cover) => deleteDialog(cover, times: 6),
  ),
  'destructive': (onCompact: albumOnCompact, dialog: deleteDialog),
};

void _renderTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('dialogs over a page with the bar clear, in the $theme theme', (
      tester,
    ) async {
      final cover = sampleCover();
      for (final MapEntry(key: state, value: scene) in _scenes.entries) {
        Future<void> draw(Size window, SamplePage page) => captureRenders(
          tester,
          page: 'dialog_$theme',
          state: state,
          widths: [window.width],
          height: window.height,
          textScales: const [1, 1.3],
          builder: (_) => osmlApp(
            tokens,
            SampleFrame(window: window, page: page, cover: cover),
          ),
          beforeCapture: (tester) =>
              _open(tester, scene.dialog(cover), reason: state),
        );

        await draw(compactWindow, scene.onCompact);
        await draw(wideWindow, albumOnWide);
      }
    });
  }
}

Future<void> _open(
  WidgetTester tester,
  Widget dialog, {
  required String reason,
}) async {
  await openOverSample(tester, place: .centred, builder: (_) => dialog);

  expect(tester.takeException(), isNull, reason: reason);
  expect(find.byType(Dialog), findsOneWidget, reason: reason);
}
