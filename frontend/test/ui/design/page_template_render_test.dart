import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/app_mark.dart';
import 'package:frontend/ui/design/display.dart';
import 'package:frontend/ui/design/page_spec.dart';
import 'package:frontend/ui/design/page_template.dart';
import 'package:frontend/ui/design/refresh_button.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/sample_bell.dart';
import 'covered_page_sample.dart';
import 'page_samples.dart';
import 'page_stage.dart';

const _bothWindows = [compactWindow, wideWindow];

/// A page in a state that its renders show.
class _Scene {
  const _Scene(
    this.state,
    this.spec, {
    this.windows = _bothWindows,
    this.bell,
    this.enter = _asOpened,
    this.times = const {'': Duration.zero},
    this.hasTargets = true,
    this.queueWidth,
  });

  final String state;
  final PageSpec Function(SamplePages pages) spec;
  final List<Size> windows;
  final Widget? bell;

  /// What a user does on the page before the picture.
  final Future<void> Function(WidgetTester tester) enter;

  /// When a picture is taken, each by the end of its name.
  final Map<String, Duration> times;

  /// Whether anything in sight can be pressed.
  final bool hasTargets;

  /// How wide the queue is that is docked beside the page, null without one.
  final double? queueWidth;
}

Future<void> _asOpened(WidgetTester _) async {}

/// Scrolls the header out of sight.
Future<void> _scrollDown(WidgetTester tester) async {
  final page = tester.getRect(find.byType(PageTemplate));
  for (var drag = 0; drag < 3; drag++) {
    await tester.dragFrom(
      page.bottomCenter - const Offset(0, 30),
      const Offset(0, -250),
    );
    await tester.pumpAndSettle();
  }
}

Future<void> _pressRefresh(WidgetTester tester) async {
  await tester.tap(find.byType(RefreshButton));
  await tester.pump();
}

/// A refresh that goes on for as long as the picture is taken.
Future<void> _endless() => Completer<void>().future;

final _scenes = [
  _Scene(
    'library',
    (pages) => pages.library(),
    bell: const SampleBell(count: 3),
  ),
  for (final width in [880, 840, 760])
    _Scene(
      'library_of_$width',
      (pages) => pages.library(),
      windows: const [wideWindow],
      queueWidth: wideWindow.width - width,
    ),
  _Scene(
    'library_selecting',
    (pages) => pages.library(isSelecting: true),
    bell: const SampleBell(count: 3),
  ),
  _Scene(
    'library_scrolled',
    (pages) => pages.library(),
    bell: const SampleBell(count: 3),
    enter: _scrollDown,
    hasTargets: false,
  ),
  _Scene(
    'album',
    (pages) => pages.album(),
    windows: const [compactWindow],
    bell: const SampleBell(count: 3),
  ),
  _Scene(
    'album_scrolled',
    (pages) => pages.album(start: const StartAtRow(0, rowHeight: 48)),
    windows: const [compactWindow],
    bell: const SampleBell(count: 3),
  ),
  _Scene(
    'home',
    (pages) => pages.home,
    windows: const [compactWindow],
    bell: const SampleBell(count: 3),
    times: const {
      '_t00': Duration.zero,
      '_t13': Duration(milliseconds: 1300),
      '_t26': Duration(milliseconds: 2600),
      '_t39': Duration(milliseconds: 3900),
    },
  ),
  _Scene(
    'settings',
    (pages) => pages.settings,
    windows: const [compactWindow],
    bell: const SampleBell(),
  ),
  _Scene('title_only', (pages) => pages.titleOnly, hasTargets: false),
  _Scene('large_title', (pages) => pages.largeTitle(onRefresh: _endless)),
  _Scene(
    'large_title_busy',
    (pages) => pages.largeTitle(onRefresh: _endless),
    enter: _pressRefresh,
  ),
  _Scene('large_title_without_refresh', (pages) => pages.largeTitle()),
  _Scene(
    'every_part',
    (pages) => pages.everyPart,
    bell: const SampleBell(count: 3),
  ),
  _Scene(
    'every_part_scrolled',
    (pages) => pages.everyPart,
    bell: const SampleBell(count: 3),
    enter: _scrollDown,
  ),
];

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
}

void _renderTests() {
  for (final scene in _scenes) {
    for (final theme in osmlThemes.keys) {
      final name = scene.state.replaceAll('_', ' ');
      testWidgets('$name: the page fits its window at both text sizes, in the '
          '$theme theme', (tester) async {
        for (final window in scene.windows) {
          await _draw(tester, scene, theme: theme, window: window);
        }
      });
    }
  }
}

Future<void> _draw(
  WidgetTester tester,
  _Scene scene, {
  required String theme,
  required Size window,
}) async {
  final cover = sampleCover();
  final pages = SamplePages(cover, isWide: window == wideWindow);
  for (final MapEntry(key: ending, value: time) in scene.times.entries) {
    await captureRenders(
      tester,
      page: 'page_${scene.state}',
      state: '$theme$ending',
      widths: [window.width],
      height: window.height,
      textScales: const [1, 1.3],
      builder: (_) => osmlApp(
        osmlThemes[theme]!,
        SampleApp(
          spec: scene.spec(pages),
          cover: cover,
          bell: scene.bell,
          queueWidth: scene.queueWidth,
        ),
      ),
      beforeCapture: (tester) async {
        await tester.pump();
        await scene.enter(tester);
        await tester.pump(time);
        expect(tester.takeException(), isNull);
        _expectInWindow(tester, window, hasTargets: scene.hasTargets);
        _expectApart(tester);
      },
    );
  }
}

/// All that can be pressed is whole between the sides of the window.
void _expectInWindow(
  WidgetTester tester,
  Size window, {
  required bool hasTargets,
}) {
  final targets = _targetsOn(tester);
  expect(targets, hasTargets ? isNotEmpty : isEmpty);
  for (final (:name, :rect) in targets) {
    expect(rect.left, greaterThanOrEqualTo(0), reason: name);
    expect(rect.right, lessThanOrEqualTo(window.width), reason: name);
  }
}

/// Neither a title, nor the mark, nor anything that can be pressed lies over
/// another of them.
void _expectApart(WidgetTester tester) {
  final parts = [
    ..._targetsOn(tester),
    for (final type in [Display, AppMark])
      for (var i = 0; i < find.byType(type).evaluate().length; i++)
        (name: '$type $i', rect: tester.getRect(find.byType(type).at(i))),
  ];
  for (final (index, one) in parts.indexed) {
    for (final other in parts.skip(index + 1)) {
      expect(
        one.rect.overlaps(other.rect),
        isFalse,
        reason: '${one.name} at ${one.rect}, ${other.name} at ${other.rect}',
      );
    }
  }
}

/// All in sight that can be pressed.
List<({String name, Rect rect})> _targetsOn(WidgetTester tester) {
  final places = placesOn(tester.element(find.byType(SampleApp)));
  return [
    for (final target
        in (places['targets']! as List<Object>).cast<Map<String, Object>>())
      if (target['rect']! case [
        final double left,
        final double top,
        final double width,
        final double height,
      ])
        (
          name: target['name']! as String,
          rect: Rect.fromLTWH(left, top, width, height),
        ),
  ];
}
