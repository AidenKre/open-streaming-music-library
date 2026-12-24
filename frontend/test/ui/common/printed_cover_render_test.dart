import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/fake_covers.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/painted_pixels.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/test_offline.dart';
import '../design/approved_cover_pictures.dart';
import 'cover_stage.dart';

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

/// The cover of an album, where it stands, and how it is drawn.
typedef _Drawn = ({Rect at, int album, CoverStyle style, CoverShape shape});

_Drawn _print(
  int album,
  Rect at, {
  CoverStyle style = .asciiFullColor,
  CoverShape shape = .square,
}) => (at: at, album: album, style: style, shape: shape);

/// The covers of the approved pages, each at its place.
final _pages = <({String page, Size screen, List<_Drawn> covers})>[
  (
    page: 'albums',
    screen: _compact,
    covers: [
      _print(22, const Rect.fromLTWH(22, 280, 166, 166)),
      _print(21, const Rect.fromLTWH(202, 280, 166, 166)),
      _print(20, const Rect.fromLTWH(22, 513, 166, 166)),
      _print(19, const Rect.fromLTWH(202, 513, 166, 166)),
      _print(0, const Rect.fromLTWH(16, 741.5, 40, 40)),
    ],
  ),
  (
    page: 'albums',
    screen: _wide,
    covers: [
      for (var tile = 0; tile < 10; tile++)
        _print(
          22 - tile,
          Offset(46.0 + tile % 5 * 163, 190.0 + tile ~/ 5 * 202) &
              const Size(140, 140),
        ),
    ],
  ),
  (
    page: 'album',
    screen: _compact,
    covers: [_print(0, const Rect.fromLTWH(18, 58, 354, 354))],
  ),
  (
    page: 'album',
    screen: _wide,
    covers: [_print(0, const Rect.fromLTWH(60, 136, 336, 336))],
  ),
  (
    page: 'home',
    screen: _compact,
    covers: [
      _print(0, const Rect.fromLTWH(26, 146, 136, 136)),
      _print(3, const Rect.fromLTWH(22, 494, 166, 166)),
      _print(6, const Rect.fromLTWH(202, 494, 166, 166)),
    ],
  ),
  (
    page: 'home',
    screen: _wide,
    covers: [_print(0, const Rect.fromLTWH(64, 100, 236, 236))],
  ),
  (
    page: 'player',
    screen: _compact,
    covers: [
      _print(0, const Rect.fromLTWH(97, 54, 196, 196)),
      _print(10, const Rect.fromLTWH(46, 718, 36, 36)),
    ],
  ),
  (
    page: 'player',
    screen: _wide,
    covers: [_print(0, const Rect.fromLTWH(72, 104, 380, 380))],
  ),
];

/// Each cover twice, as its picture and beside or below it printed.
final _pairs = <({String page, Size screen, List<_Drawn> covers})>[
  (
    page: 'grid',
    screen: _compact,
    covers: [
      for (final (row, album) in const [22, 20, 18].indexed)
        ..._pairOf(
          album,
          Rect.fromLTWH(22, 20 + 180.0 * row, 166, 166),
          const Offset(180, 0),
        ),
      ..._pairOf(
        24,
        const Rect.fromLTWH(65, 570, 80, 80),
        const Offset(180, 0),
        shape: .round,
      ),
      ..._pairOf(
        10,
        const Rect.fromLTWH(85, 680, 40, 40),
        const Offset(180, 0),
      ),
    ],
  ),
  (
    page: 'grid',
    screen: _wide,
    covers: [
      for (var tile = 0; tile < 7; tile++)
        ..._pairOf(
          22 - tile,
          Rect.fromLTWH(46 + 170.0 * tile, 40, 150, 150),
          const Offset(0, 170),
        ),
    ],
  ),
  (
    page: 'large',
    screen: _compact,
    covers: _pairOf(
      21,
      const Rect.fromLTWH(18, 40, 354, 354),
      const Offset(0, 374),
    ),
  ),
  (
    page: 'large',
    screen: _wide,
    covers: _pairOf(
      21,
      const Rect.fromLTWH(200, 200, 380, 380),
      const Offset(480, 0),
    ),
  ),
];

List<_Drawn> _pairOf(
  int album,
  Rect at,
  Offset toPrint, {
  CoverShape shape = .square,
}) => [
  _print(album, at, style: .plain, shape: shape),
  _print(album, at.shift(toPrint), shape: shape),
];

void main() {
  setUpAll(loadAppFonts);

  _pageTests();
  _pairTests();
  _inkTests();
}

void _pageTests() {
  for (final (:page, :screen, :covers) in _pages) {
    for (final theme in osmlThemes.keys) {
      testWidgets('the covers of the $page page at ${screen.width.round()} are '
          'printed where the approved ones stand, $theme', (tester) async {
        await _draw(tester, covers, page: page, theme: theme, screen: screen);
      });
    }
  }
}

void _pairTests() {
  for (final (:page, :screen, :covers) in _pairs) {
    for (final theme in osmlThemes.keys) {
      testWidgets('covers in the $page at ${screen.width.round()} have their '
          'print beside the picture, $theme', (tester) async {
        await _draw(
          tester,
          covers,
          page: 'pairs_$page',
          theme: theme,
          screen: screen,
        );
      });
    }
  }
}

void _inkTests() {
  for (final (:page, :screen, :covers) in [
    ..._pages.where((it) => it.page == 'albums'),
    for (final pair in _pairs)
      (page: 'pairs_${pair.page}', screen: pair.screen, covers: pair.covers),
  ]) {
    testWidgets("the covers of $page at ${screen.width.round()} are printed in "
        "the dark theme's inks, the same in both themes", (tester) async {
      final printed = <String, List<PaintedPixels>>{};
      for (final theme in osmlThemes.keys) {
        // Or the second theme shows the prints of the first.
        imageCache
          ..clear()
          ..clearLiveImages();
        printed[theme] = await _draw(
          tester,
          [
            for (final (:at, :album, :style, :shape) in covers)
              _print(
                album,
                at,
                style: style == .plain ? .plain : .asciiThemeInks,
                shape: shape,
              ),
          ],
          page: 'inks_$page',
          theme: theme,
          screen: screen,
        );
      }

      final bytes = printed.map(
        (theme, prints) => MapEntry(theme, [
          for (final print in prints) print.bytesIn(Rect.largest),
        ]),
      );
      expect(bytes['dark'], isNotEmpty);
      expect(bytes['light'], bytes['dark']);
      for (final print in printed['dark']!) {
        expect(print.coloursIn(Rect.largest).where(_isGreen), isEmpty);
      }
    });
  }
}

/// Whether [color] is clearly greener than it is red and blue. No mixture of
/// the two inks, the text colour and the paper of the dark theme is.
bool _isGreen(Color color) => color.g > max(color.r, color.b) + 2.5 / 255;

/// The pixels of every print among [covers], after they were drawn.
Future<List<PaintedPixels>> _draw(
  WidgetTester tester,
  List<_Drawn> covers, {
  required String page,
  required String theme,
  required Size screen,
}) async {
  final pictures = <int, ui.Image>{};
  await tester.runAsync(() async {
    for (final (at: _, :album, style: _, shape: _) in covers) {
      pictures[album] ??= await approvedCoverPicture(album);
    }
  });
  final cache = FakeCovers(ready: pictures);
  final offline = TestOffline(false);
  final prints = <PaintedPixels>[];
  await captureRenders(
    tester,
    page: 'printed_$page',
    state: theme,
    widths: [screen.width],
    height: screen.height,
    builder: (_) => onGround(
      osmlThemes[theme]!,
      Stack(
        children: [
          for (final (index, (:at, :album, :style, :shape)) in covers.indexed)
            Positioned.fromRect(
              key: ValueKey(index),
              rect: at,
              child: ProviderScope(
                child: CoverScope(
                  covers: cache,
                  offline: offline,
                  style: style,
                  child: Cover(album, shape: shape),
                ),
              ),
            ),
        ],
      ),
    ),
    beforeCapture: (tester) async {
      final shown = find.byType(Cover);
      await runAsyncUntil(
        tester,
        () =>
            find.byType(CoverPlaceholder).evaluate().isEmpty &&
            shown.evaluate().every(
              (cover) => pictureIn(tester, find.byWidget(cover.widget)) != null,
            ),
        reason: 'every cover to have its picture',
      );

      expect(tester.takeException(), isNull);
      for (final (index, drawn) in covers.indexed) {
        final cover = shown.at(index);
        expect(tester.getRect(cover), drawn.at, reason: '$index');
        // A print is as wide as the next of the fixed widths.
        expect(
          pictureIn(tester, cover)!.width,
          drawn.style == .plain
              ? 112
              : greaterThanOrEqualTo(2 * drawn.at.width),
          reason: '$index',
        );
        if (drawn.style != .plain) {
          prints.add(await _pixelsOf(tester, pictureIn(tester, cover)!));
        }
      }
    },
  );
  return prints;
}

Future<PaintedPixels> _pixelsOf(WidgetTester tester, ui.Image image) async {
  final pixels = await tester.runAsync(image.toByteData);
  return PaintedPixels(
    pixels!.buffer.asUint8List(),
    width: image.width,
    height: image.height,
  );
}
