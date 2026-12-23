import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/rain_drips.dart';
import 'package:frontend/ui/design/rain_layer.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import 'covered_page_sample.dart';
import 'rain_sample.dart';

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

/// An approved page over which it rains. A page with a [bar] is as high as the
/// window, and the bar covers the lowest [barHeight] of it.
typedef _Scene = ({
  String state,
  Size size,
  SamplePage page,
  SamplePage? bar,
  double barHeight,
});

final _scenes = <_Scene>[
  (
    state: 'home',
    size: _compact,
    page: homeOnCompact,
    bar: homeBarOnCompact,
    barHeight: 112,
  ),
  (state: 'home', size: _wide, page: homeOnWide, bar: barOnWide, barHeight: 62),
  (
    state: 'home_queue',
    size: _wide,
    page: homeOnWideWithQueue,
    bar: barOnWide,
    barHeight: 62,
  ),
  (
    state: 'sign_in',
    size: _compact,
    page: signInOnCompact,
    bar: null,
    barHeight: 0,
  ),
  (state: 'sign_in', size: _wide, page: signInOnWide, bar: null, barHeight: 0),
];

/// The moments the approved pages are drawn at, in tenths of a second.
const _moments = [0, 13, 26, 39];

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
}

Widget _window(_Scene scene, OsmlTokens tokens, ui.Image cover) {
  final top = scene.size.height - scene.barHeight;
  final firstInk = tokens.color(.firstInk);
  final secondInk = tokens.color(.secondInk);
  final background = tokens.color(.background);
  return Stack(
    fit: StackFit.expand,
    children: [
      scene.page.build(
        tokens,
        cover,
        onGround: RainLayer(
          isFalling: true,
          firstInk: firstInk,
          secondInk: secondInk,
          background: background,
          edge: scene.bar == null ? null : top,
        ),
      ),
      if (scene.bar case final bar?)
        Positioned.fill(
          top: top,
          child: Stack(
            fit: StackFit.expand,
            children: [
              bar.build(tokens, cover, top: top),
              RainDrips(
                isFalling: true,
                firstInk: firstInk,
                secondInk: secondInk,
                background: background,
              ),
            ],
          ),
        ),
    ],
  );
}

void _renderTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('rain behind the text, the covers and the panels of a page, '
        'with and without a bar to land on, in the $theme theme', (
      tester,
    ) async {
      final cover = sampleCover();
      for (final scene in _scenes) {
        for (final tenths in _moments) {
          await captureRenders(
            tester,
            page: 'rain_$theme',
            state: '${scene.state}_t${'$tenths'.padLeft(2, '0')}',
            widths: [scene.size.width],
            height: scene.size.height,
            textScales: [1, if (tenths == 13) 1.3],
            builder: (_) => _window(scene, tokens, cover),
            beforeCapture: (tester) =>
                tester.pump(Duration(milliseconds: 100 * tenths)),
          );
          expect(tester.takeException(), isNull, reason: scene.state);
        }
      }
    });
  }
}
