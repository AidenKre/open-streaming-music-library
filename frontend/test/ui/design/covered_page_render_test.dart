import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/panel_route.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import 'covered_page_sample.dart';
import 'panel_stage.dart';
import 'sample_pictures.dart';

/// A page behind an open panel, as the approved pages show it. [panel] is the
/// size of the panel.
class _Scene {
  const _Scene({
    required this.state,
    required this.window,
    required this.page,
    required this.place,
    required this.panel,
  });

  final String state;
  final Size window;
  final SamplePage page;
  final PanelPlace place;
  final Size panel;
}

final _scenes = [
  const _Scene(
    state: 'dialog',
    window: compactWindow,
    page: albumOnCompact,
    place: .centred,
    panel: Size(358, 382),
  ),
  _Scene(
    state: 'dialog',
    window: wideWindow,
    page: albumOnWide,
    place: .centred,
    panel: const Size(440, 382),
  ),
  const _Scene(
    state: 'item_menu',
    window: compactWindow,
    page: albumsOnCompact,
    place: .bottom,
    panel: Size(378, 506),
  ),
];

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
}

void _renderTests() {
  for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
    testWidgets('a page behind a dialog and behind the item menu, with the bar '
        'clear, in the $theme theme', (tester) async {
      final cover = sampleCover();
      for (final scene in _scenes) {
        await captureRenders(
          tester,
          page: 'covered_page_$theme',
          state: scene.state,
          widths: [scene.window.width],
          height: scene.window.height,
          textScales: const [1, 1.3],
          builder: (_) => osmlApp(
            tokens,
            SampleFrame(window: scene.window, page: scene.page, cover: cover),
          ),
          beforeCapture: (tester) => openOverSample(
            tester,
            place: scene.place,
            builder: (context) => SizedBox.fromSize(
              size: scene.panel,
              child: ColoredBox(color: context.osml.color(.panelAlt)),
            ),
          ),
        );
        expect(tester.takeException(), isNull, reason: scene.state);
      }
    });
  }
}
