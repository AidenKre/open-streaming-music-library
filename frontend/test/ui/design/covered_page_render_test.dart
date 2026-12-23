import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/covered_page.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import 'covered_page_sample.dart';

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

/// A page behind an open panel, as the approved pages show it. [panel] is the
/// place of the panel, and [dim] how dense the ground lies over the page.
class _Scene {
  const _Scene({
    required this.state,
    required this.size,
    required this.page,
    required this.bar,
    required this.heights,
    required this.panel,
    required this.blursPage,
    required this.dim,
  });

  final String state;
  final Size size;
  final SamplePage page;
  final SamplePage bar;
  final ClearHeights heights;
  final Rect panel;
  final bool blursPage;
  final ({double dark, double light}) dim;
}

const _scenes = [
  _Scene(
    state: 'dialog',
    size: _compact,
    page: albumOnCompact,
    bar: barOnCompact,
    heights: (bar: 112, tabs: 56),
    panel: Rect.fromLTWH(16, 221, 358, 382),
    blursPage: true,
    dim: (dark: 0.8, light: 0.8),
  ),
  _Scene(
    state: 'dialog',
    size: _wide,
    page: albumOnWide,
    bar: barOnWide,
    heights: (bar: 62, tabs: 0),
    panel: Rect.fromLTWH(420, 199, 440, 382),
    blursPage: true,
    dim: (dark: 0.8, light: 0.8),
  ),
  _Scene(
    state: 'item_menu',
    size: _compact,
    page: albumsOnCompact,
    bar: barOnCompact,
    heights: (bar: 112, tabs: 56),
    panel: Rect.fromLTRB(6, 282, 384, 788),
    blursPage: false,
    dim: (dark: 0.72, light: 0.8),
  ),
];

/// A frame that shows [scene], with a plain sheet in the place of the panel
/// once it is open.
class _Window extends StatefulWidget {
  const _Window({
    required this.scene,
    required this.tokens,
    required this.cover,
  });

  final _Scene scene;
  final OsmlTokens tokens;
  final ui.Image cover;

  @override
  State<_Window> createState() => _WindowState();
}

class _WindowState extends State<_Window> {
  final _area = PanelArea();
  bool _isOpen = false;

  @override
  void initState() {
    super.initState();
    final (:bar, :tabs) = widget.scene.heights;
    _area.setHeights(bar: bar, tabs: tabs);
  }

  void open() {
    _area.enter(
      blursPage: widget.scene.blursPage,
      cancel: () => true,
      remove: () {},
    );
    setState(() => _isOpen = true);
  }

  @override
  void dispose() {
    _area.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final _Window(:scene, :tokens, :cover) = widget;
    final (:bar, :tabs) = _area.clearHeights.value;
    final dim = tokens == OsmlTokens.dark ? scene.dim.dark : scene.dim.light;

    return Stack(
      children: [
        Positioned.fill(
          bottom: bar,
          child: CoveredPage(
            area: _area,
            child: scene.page.build(tokens, cover),
          ),
        ),
        Positioned.fill(
          top: scene.size.height - bar,
          child: scene.bar.build(tokens, cover, top: scene.size.height - bar),
        ),
        if (_isOpen) ...[
          Positioned.fill(
            bottom: scene.blursPage ? bar : tabs,
            child: ColoredBox(
              color: tokens.color(.background).withValues(alpha: dim),
            ),
          ),
          Positioned.fromRect(
            rect: scene.panel,
            child: ColoredBox(color: tokens.color(.panelAlt)),
          ),
        ],
      ],
    );
  }
}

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
          widths: [scene.size.width],
          height: scene.size.height,
          textScales: const [1, 1.3],
          builder: (context) =>
              _Window(scene: scene, tokens: tokens, cover: cover),
          beforeCapture: (tester) async {
            tester.state<_WindowState>(find.byType(_Window)).open();
            await tester.pump();
          },
        );
        expect(tester.takeException(), isNull, reason: scene.state);
      }
    });
  }
}
