import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/menu.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import 'approved_places.dart';
import 'covered_page_sample.dart';
import 'menu_sample.dart';
import 'panel_stage.dart';
import 'sample_pictures.dart';

void main() {
  setUpAll(loadAppFonts);

  _renderTests();
}

/// A menu over a page of the app.
class _Scene {
  const _Scene(
    this.state, {
    this.window = compactWindow,
    this.page = albumsOnCompact,
    required this.anchor,
    required this.menu,
    this.hovered,
    this.approved = const {},
  });

  final String state;
  final Size window;
  final SamplePage page;

  /// Null for a sheet from the bottom.
  final Rect? anchor;
  final Widget Function(ui.Image cover) menu;

  /// The item a mouse is over.
  final String? hovered;

  /// Where the letters of the lines begin on the approved page. The approved
  /// menus have a row 'Select' too, of 44 pixels: in a menu the rows after it
  /// stand that much higher here, and in a sheet the ones before it that much
  /// lower. The tabs, and with them the sheets, are 2 pixels lower here.
  final Map<String, Offset> approved;
}

/// The field that opens the sort menu.
const _sortField = Rect.fromLTWH(16, 166, 168, 44);
const _sortFieldOnWide = Rect.fromLTWH(92, 122, 196, 44);

final _scenes = [
  const _Scene(
    'sort',
    anchor: _sortField,
    menu: sortMenu,
    approved: {
      'SORT BY': Offset(34, 228),
      'Recently added': Offset(70, 267),
      'Title': Offset(70, 311),
      'Artist': Offset(70, 355),
      'Year': Offset(70, 399),
      'Recently played': Offset(70, 443),
    },
  ),
  const _Scene(
    'sheet_of_album',
    anchor: null,
    menu: albumMenuSheet,
    approved: {
      'Long Division': Offset(84, 362),
      'The Quiet Engines · 2021': Offset(84, 382),
      'Play': Offset(70, 435),
      'Shuffle': Offset(70, 479),
      '+ Queue': Offset(70, 523),
      'Play next': Offset(244, 523),
      'Download': Offset(70, 567),
      'Delete downloads': Offset(70, 611),
      'Go to artist': Offset(70, 655),
      'Get info': Offset(70, 699),
      'Convert': Offset(70, 743),
    },
  ),
  const _Scene(
    'sheet_of_artist',
    anchor: null,
    menu: artistMenuSheet,
    approved: {
      'Mira Velde': Offset(84, 406),
      'Play': Offset(70, 479),
      '+ Queue': Offset(70, 567),
      'Convert': Offset(70, 743),
    },
  ),
  const _Scene(
    'sheet_of_track',
    page: albumOnCompact,
    anchor: null,
    menu: trackMenuSheet,
    approved: {
      'Soft Moon': Offset(84, 406),
      'Play': Offset(70, 479),
      '+ Queue': Offset(70, 523),
      'Go to album': Offset(70, 567),
      'Delete download': Offset(70, 655),
      'Convert': Offset(70, 743),
    },
  ),
  const _Scene('every_kind', anchor: _sortField, menu: menuOfEveryKind),
  const _Scene('offline', anchor: _sortField, menu: offlineMenu),
  const _Scene('scrolling', anchor: _sortField, menu: yearMenu),
  _Scene(
    'sort',
    window: wideWindow,
    page: albumOnWide,
    anchor: _sortFieldOnWide,
    menu: sortMenu,
    approved: const {
      'SORT BY': Offset(110, 184),
      'Recently added': Offset(146, 223),
      'Recently played': Offset(146, 399),
    },
  ),
  _Scene(
    'album',
    window: wideWindow,
    page: albumOnWide,
    anchor: const Rect.fromLTWH(462, 246, 0, 0),
    menu: albumMenu,
    approved: const {
      'Long Division': Offset(480, 264),
      'The Quiet Engines · 2021 · 11 tracks': Offset(480, 284),
      'Play': Offset(524, 329),
      'Shuffle': Offset(524, 373),
      '+ Queue': Offset(524, 417),
      'Play next': Offset(678, 417),
      'Download': Offset(524, 461),
      'Delete downloads': Offset(524, 505),
      'Go to artist': Offset(524, 549),
      'Get info': Offset(524, 593),
      'Convert': Offset(524, 637),
    },
  ),
  _Scene(
    'artist',
    window: wideWindow,
    page: albumOnWide,
    anchor: const Rect.fromLTWH(250, 192, 0, 0),
    menu: artistMenu,
    approved: const {
      'Mira Velde': Offset(268, 210),
      'Play': Offset(312, 275),
      'Play next': Offset(466, 363),
      'Convert': Offset(312, 539),
    },
  ),
  _Scene(
    'track',
    window: wideWindow,
    page: albumOnWide,
    anchor: const Rect.fromLTWH(790, 206, 0, 0),
    menu: trackMenu,
    approved: const {
      'Soft Moon': Offset(808, 224),
      'Play': Offset(852, 289),
      'Play next': Offset(1006, 333),
      'Go to album': Offset(852, 377),
      'Convert': Offset(852, 553),
    },
  ),
  _Scene(
    'every_kind',
    window: wideWindow,
    page: albumOnWide,
    anchor: const Rect.fromLTWH(470, 216, 132, 44),
    menu: menuOfEveryKind,
    hovered: 'Get info',
  ),
];

Future<void> _open(WidgetTester tester, _Scene scene, ui.Image cover) async {
  final anchor = scene.anchor;
  if (anchor == null) {
    return openOverSample(
      tester,
      place: .bottom,
      builder: (_) => scene.menu(cover),
    );
  }
  unawaited(
    showMenu(
      tester.element(find.byKey(samplePageKey)),
      anchor: anchor,
      builder: (_) => scene.menu(cover),
    ),
  );
  await tester.pumpAndSettle();
}

void _expectAsApproved(WidgetTester tester, _Scene scene) {
  for (final MapEntry(key: words, value: at) in scene.approved.entries) {
    expect(
      tester.getTopLeft(find.text(words)),
      within(distance: approvedLetterTolerance, from: at),
      reason: '${scene.state}: $words',
    );
  }
}

/// Draws [scene] in the theme called [theme], at each text scale.
Future<void> _render(
  WidgetTester tester,
  _Scene scene,
  ui.Image cover,
  String theme,
) async {
  TestGesture? mouse;
  await captureRenders(
    tester,
    page: 'menu_$theme',
    state: scene.state,
    widths: [scene.window.width],
    height: scene.window.height,
    textScales: const [1, 1.3],
    builder: (_) => osmlApp(
      osmlThemes[theme]!,
      SampleFrame(window: scene.window, page: scene.page, cover: cover),
    ),
    beforeCapture: (tester) async {
      await mouse?.removePointer();
      mouse = null;
      await _open(tester, scene, cover);
      if (scene.hovered case final hovered?) {
        mouse = await mouseAt(tester, tester.getCenter(find.text(hovered)));
        await tester.pumpAndSettle();
      }

      expect(tester.takeException(), isNull, reason: scene.state);
      if (tester.platformDispatcher.textScaleFactor == 1) {
        _expectAsApproved(tester, scene);
      }
    },
  );
  await mouse?.removePointer();
}

void _renderTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets('menus over a page and in a sheet from the bottom, in the '
        '$theme theme', (tester) async {
      final cover = sampleCover();
      for (final scene in _scenes) {
        await _render(tester, scene, cover, theme);
      }
    });
  }
}
