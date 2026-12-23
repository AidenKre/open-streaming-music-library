import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/page_frame_scope.dart';
import 'package:frontend/ui/design/panel_area.dart';
import 'package:frontend/ui/design/slab.dart';
import 'package:frontend/ui/shell/app_frame.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../design/covered_page_sample.dart' show sampleCover;
import '../design/print_piece.dart' show linesOf;
import 'app_frame_samples.dart';

/// What a picture shows of the frame.
class _Scene {
  const _Scene(
    this.state,
    this.tab, {
    this.queueCount = 7,
    this.hasBanner = false,
    this.hasSelectBar = false,
    this.showsTopBar = false,
    this.hasDialog = false,
    this.themes = const ['dark'],
    this.textScales = const [1],
  });

  final String state;
  final ShellTab tab;
  final int queueCount;
  final bool hasBanner;
  final bool hasSelectBar;
  final bool showsTopBar;
  final bool hasDialog;
  final List<String> themes;
  final List<double> textScales;
}

const _bothThemes = ['dark', 'light'];
const _bothScales = [1.0, 1.3];

const _scenes = [
  _Scene('home', .home, themes: _bothThemes),
  _Scene('library', .library, themes: _bothThemes),
  _Scene('search', .search),
  _Scene('queue', .queue),
  _Scene('queue_empty', .home, queueCount: 0),
  _Scene('banner', .library, hasBanner: true, textScales: _bothScales),
  _Scene('page_bar', .library, hasSelectBar: true),
  _Scene('top_bar', .search, showsTopBar: true, textScales: _bothScales),
  _Scene('dialog', .library, hasDialog: true),
];

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
}

void _renderTests() {
  for (final scene in _scenes) {
    for (final theme in scene.themes) {
      testWidgets('the frame with ${scene.state.replaceAll('_', ' ')} has its '
          'tabs where the approved page has them, $theme', (tester) async {
        await _drawScene(tester, scene, theme);
      });
    }
  }
}

Future<void> _drawScene(WidgetTester tester, _Scene scene, String theme) async {
  final cover = sampleCover();
  await captureRenders(
    tester,
    page: 'app_frame',
    state: '${scene.state}_$theme',
    widths: [390, if (theme == 'dark') 430],
    textScales: scene.textScales,
    builder: (_) => osmlApp(osmlThemes[theme]!, _SceneFrame(scene, cover)),
    beforeCapture: (tester) async {
      await tester.pumpAndSettle();
      if (scene.hasDialog) {
        tester.state<_DialogState>(find.byType(_Dialog)).open();
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      _expectTabs(tester, scene);
      if (scene.hasDialog) {
        final dimmed = find.byKey(const ValueKey('dimmed'));
        expect(tester.getRect(dimmed).bottom, 732);
      }
    },
  );
}

/// The frame of a [scene], with the sample parts in its places.
class _SceneFrame extends StatelessWidget {
  const _SceneFrame(this.scene, this.cover);

  final _Scene scene;
  final ui.Image cover;

  @override
  Widget build(BuildContext context) {
    final page = SampleFramePage(
      title: scene.tab.label,
      cover: cover,
      selectBar: scene.hasSelectBar ? const SampleSelectBar() : null,
    );
    return _Dialog(
      frameOf: (page) => AppFrame(
        tab: scene.tab,
        onSelectTab: (_) {},
        queueCount: scene.queueCount,
        showsTopBar: scene.showsTopBar,
        topBarActions: sampleActions,
        bell: const SampleBell(),
        banners: [if (scene.hasBanner) const SampleBanner()],
        miniPlayer: (_, _) => SampleMiniPlayer(cover: cover),
        onOpenPlayer: () {},
        onBottomHeightChanged: (_) {},
        child: page,
      ),
      page: page,
    );
  }
}

/// A frame around [page], and over it, once it is open, a plain dialog in the
/// place of an approved one. The dimmed ground of the dialog ends where the
/// panel area of the frame says.
class _Dialog extends StatefulWidget {
  const _Dialog({required this.frameOf, required this.page});

  final Widget Function(Widget page) frameOf;
  final Widget page;

  @override
  State<_Dialog> createState() => _DialogState();
}

class _DialogState extends State<_Dialog> {
  final _pageKey = GlobalKey();
  PanelArea? _area;

  void open() {
    final area = PageFrameScope.panelAreaOf(_pageKey.currentContext!)
      ..enter(
        blursPage: true,
        coversPlayer: false,
        cancel: () => true,
        remove: () {},
      );
    setState(() => _area = area);
  }

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.frameOf(KeyedSubtree(key: _pageKey, child: widget.page)),
        if (_area case final area?) ...[
          Positioned.fill(
            key: const ValueKey('dimmed'),
            bottom: area.clearHeights.value.bar,
            child: ColoredBox(
              color: osml.color(.background).withValues(alpha: 0.8),
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            top: 221,
            height: 382,
            child: ColoredBox(color: osml.color(.panelAlt)),
          ),
        ],
      ],
    );
  }
}

/// Where the approved pages have the middle of the signs and of the names of
/// the tabs, and that of the slab under the shown one.
const _signsAt = 801.5;
const _namesAt = 818.0;
const _slabAt = 809.0;

void _expectTabs(WidgetTester tester, _Scene scene) {
  final width = tester.getSize(find.byType(AppFrame)).width;
  final isTextUnscaled = tester.platformDispatcher.textScaleFactor == 1;
  final lines = [
    for (final line in linesOf(tester, find.byType(AppFrame)))
      if (line.rect.top > 788) line,
  ];
  Rect placeOf(String text) =>
      lines.singleWhere((line) => line.text == text).rect;

  final queue = scene.queueCount == 0 ? 'Queue' : 'Queue 7';
  for (final (index, (sign, name)) in [
    (r'/^\', 'Home'),
    ('[#]', 'Library'),
    (r'o\', 'Search'),
    (':=', queue),
  ].indexed) {
    final middle = width * (index + 0.5) / 4;
    expect(placeOf(sign).center.dx, closeTo(middle, 2), reason: sign);
    expect(placeOf(name).center.dx, closeTo(middle, 2), reason: name);
    if (isTextUnscaled) {
      expect(placeOf(sign).center.dy, closeTo(_signsAt, 2), reason: sign);
      expect(placeOf(name).center.dy, closeTo(_namesAt, 2), reason: name);
    }
    expect(placeOf(name).top, greaterThan(placeOf(sign).center.dy));
    expect(placeOf(name).bottom, lessThan(844));
  }

  final slab = find.byElementPredicate(
    (part) =>
        part.widget is Slab &&
        tester.getCenter(find.byWidget(part.widget)).dy > 788,
  );
  expect(
    tester.getCenter(slab).dx,
    closeTo(width * (scene.tab.index + 0.5) / 4, 1),
  );
  if (isTextUnscaled) {
    expect(tester.getCenter(slab).dy, closeTo(_slabAt, 1));
    expect(tester.getSize(slab), const Size(78, 40));
  }
}
