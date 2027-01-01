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
import 'page_samples.dart';
import 'page_stage.dart';
import 'print_piece.dart';
import 'sample_pictures.dart';

/// A page in a state that its renders show.
class _Scene {
  const _Scene(
    this.state,
    this.spec, {
    this.bell,
    this.enter = _asOpened,
    this.hasTargets = true,
    this.queueWidth,
  });

  final String state;
  final PageSpec Function(SamplePages pages) spec;
  final Widget? bell;

  /// What a user does on the page before the picture.
  final Future<void> Function(WidgetTester tester) enter;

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
  _Scene('title_only', (pages) => pages.titleOnly, hasTargets: false),
  _Scene('large_title', (pages) => pages.largeTitle(onRefresh: _endless)),
  _Scene(
    'large_title_busy',
    (pages) => pages.largeTitle(onRefresh: _endless),
    enter: _pressRefresh,
  ),
  _Scene('large_title_without_refresh', (pages) => pages.largeTitle()),
  _Scene('long_word', (pages) => pages.longWord),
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
  _narrowPageTests();
}

void _renderTests() {
  for (final scene in _scenes) {
    for (final theme in osmlThemes.keys) {
      final name = scene.state.replaceAll('_', ' ');
      testWidgets('$name: the page fits its window at both text sizes, in the '
          '$theme theme', (tester) async {
        for (final window in const [compactWindow, wideWindow]) {
          await _draw(tester, scene, theme: theme, window: window);
        }
      });
    }
  }
}

void _narrowPageTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets('beside a docked queue all that can be pressed on a page with '
        'every part stays on the page, in the $theme theme', (tester) async {
      for (final width in [880.0, 840.0, 760.0]) {
        final scene = _Scene(
          'every_part_of_${width.toInt()}',
          (pages) => pages.everyPart,
          bell: const SampleBell(count: 3),
          queueWidth: wideWindow.width - width,
        );
        await _draw(tester, scene, theme: theme, window: wideWindow);

        final page = find.byType(PageTemplate);
        expect(tester.getRect(page).width, width);
        for (final (:name, :rect) in targetsOf(tester, page)) {
          expect(rect.right, lessThanOrEqualTo(width), reason: '$width: $name');
        }
      }
    });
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
  await captureRenders(
    tester,
    page: 'page_${scene.state}',
    state: theme,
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
      await tester.pump();
      expect(tester.takeException(), isNull);
      _expectInWindow(tester, window, hasTargets: scene.hasTargets);
      _expectApart(tester);
    },
  );
}

/// All that can be pressed is whole between the sides of the window.
void _expectInWindow(
  WidgetTester tester,
  Size window, {
  required bool hasTargets,
}) {
  final targets = targetsOf(tester, find.byType(SampleApp));
  expect(targets, hasTargets ? isNotEmpty : isEmpty);
  for (final (:name, :rect) in targets) {
    expect(rect.left, greaterThanOrEqualTo(0), reason: name);
    expect(rect.right, lessThanOrEqualTo(window.width), reason: name);
  }
  // One that is wholly outside is no target.
  final refresh = find.byType(RefreshButton);
  for (var i = 0; i < refresh.evaluate().length; i++) {
    expect(
      tester.getRect(refresh.at(i)).right,
      lessThanOrEqualTo(window.width),
    );
  }
}

/// Neither a title, nor the mark, nor anything that can be pressed lies over
/// another of them.
void _expectApart(WidgetTester tester) {
  final parts = [
    ...targetsOf(tester, find.byType(SampleApp)),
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
