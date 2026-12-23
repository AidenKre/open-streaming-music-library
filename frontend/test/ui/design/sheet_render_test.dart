import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/sheet.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import 'covered_page_sample.dart';
import 'panel_stage.dart';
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

  bool get _isCompact => window == compactWindow;
  ClearHeights get heights => _isCompact ? compactBar : wideBar;
  SamplePage get bar => _isCompact ? barOnCompact : barOnWide;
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
    sheet: albumMenu,
  ),
  _Scene(
    'narrow',
    window: wideWindow,
    page: albumOnWide,
    sheet: deleteQuestion,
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

const _pageKey = ValueKey('page');

/// The frame of the app, with the page and the bar of [scene].
class _Window extends StatelessWidget {
  const _Window(this.scene, this.cover);

  final _Scene scene;
  final ui.Image cover;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final heights = scene.heights;
    return PanelFrame(
      heights: heights,
      page: KeyedSubtree(key: _pageKey, child: scene.page.build(osml, cover)),
      bar: scene.bar.build(osml, cover, top: scene.window.height - heights.bar),
    );
  }
}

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
              osmlApp(tokens, _Window(scene, cover)),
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
            unawaited(
              showPanel<void>(
                tester.element(find.byKey(_pageKey)),
                place: scene.place,
                builder: (_) => scene.sheet(cover),
              ),
            );
            await tester.pumpAndSettle();

            expect(tester.takeException(), isNull, reason: scene.state);
            expect(find.byType(Sheet), findsOneWidget, reason: scene.state);
          },
        );
      }
    });
  }
}
