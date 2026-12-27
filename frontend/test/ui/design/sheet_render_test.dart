import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import 'covered_page_sample.dart';
import 'menu_sample.dart';
import 'panel_stage.dart';
import 'sample_pictures.dart';
import 'sheet_sample.dart';

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
}

/// A sheet over a page of the app.
class _Scene {
  const _Scene(
    this.state, {
    this.window = compactWindow,
    this.page = albumOnCompact,
    this.place = PanelPlace.centred,
    this.keyboard = 0,
    required this.sheet,
  });

  final String state;
  final Size window;
  final SamplePage page;
  final PanelPlace place;

  /// The height of the on-screen keyboard.
  final double keyboard;
  final Widget Function(ui.Image cover) sheet;
}

final _scenes = [
  _Scene('short', sheet: (_) => folderQuestion()),
  _Scene(
    'over_settings',
    page: settingsOnCompact,
    sheet: (_) => folderQuestion(),
  ),
  _Scene('scrolling', sheet: (cover) => changedDownloads(cover, count: 8)),
  _Scene('keyboard', keyboard: 336, sheet: (_) => deletionReview()),
  _Scene(
    'from_bottom',
    page: albumsOnCompact,
    place: PanelPlace.bottom,
    sheet: albumMenuSheet,
  ),
  _Scene(
    'narrow',
    window: wideWindow,
    page: albumOnWide,
    sheet: (_) => folderQuestion(width: .narrow),
  ),
  _Scene(
    'medium',
    window: wideWindow,
    page: albumOnWide,
    sheet: (_) => folderQuestion(),
  ),
  _Scene(
    'wide',
    window: wideWindow,
    page: albumOnWide,
    sheet: (cover) => changedDownloads(cover, count: 3),
  ),
];

void _renderTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('sheets over a page in each place and width, in the $theme '
        'theme', (tester) async {
      addTearDown(tester.view.reset);
      final cover = sampleCover();
      for (final scene in _scenes) {
        await captureRenders(
          tester,
          page: 'sheet_$theme',
          state: scene.state,
          widths: [scene.window.width],
          height: scene.window.height,
          textScales: const [1, 1.3],
          builder: (_) => Stack(
            children: [
              osmlApp(
                tokens,
                SampleFrame(
                  window: scene.window,
                  page: scene.page,
                  cover: cover,
                ),
              ),
              Align(
                alignment: Alignment.bottomCenter,
                child: ColoredBox(
                  color: tokens.color(.border),
                  child: SizedBox(
                    width: double.infinity,
                    height: scene.keyboard,
                  ),
                ),
              ),
            ],
          ),
          beforeCapture: (tester) async {
            tester.view.viewInsets = FakeViewPadding(
              bottom: scene.keyboard * tester.view.devicePixelRatio,
            );
            await openOverSample(
              tester,
              place: scene.place,
              builder: (_) => scene.sheet(cover),
            );

            expect(tester.takeException(), isNull, reason: scene.state);
            expect(find.byType(Sheet), findsOneWidget, reason: scene.state);
          },
        );
      }
    });
  }
}
