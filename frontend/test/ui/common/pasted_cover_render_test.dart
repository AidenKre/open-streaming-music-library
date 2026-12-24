// Printed covers as an approved page holds them: on cards, and the large ones
// of the album page, of Home and of the player.
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/app_settings.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/cover_printer.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/cover_plates.dart';
import 'package:frontend/ui/design/cover_print_job.dart';
import 'package:frontend/ui/design/layout.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/fake_covers.dart';
import '../../helpers/held_prints.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/painted_pixels.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/test_offline.dart';
import '../design/approved_places.dart';
import '../design/sample_pictures.dart';
import 'approved_cards.dart';
import 'cover_stage.dart';

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

/// A dark part of a cover and how bright the approved page has it on average,
/// from 0 to 255. Both themes have it alike. The covers there are toned down.
typedef _DarkPart = ({Rect at, double brightness});

typedef _Page = ({
  String name,
  Size screen,
  List<PlacedPart> parts,
  List<_DarkPart> dark,
});

/// The numbers of the albums whose pictures the approved cards have.
const _numbers = <SamplePicture, int>{
  .saltAndSignal: 0,
  .nightGlass: 3,
  .lowTideHymns: 6,
  .cinderRoad: 9,
  .harbourLights: 12,
  .tidalGlass: 13,
  .lampRow: 14,
  .northboundLight: 15,
  .greyWeather: 16,
  .ferrySongs: 17,
  .weatherReport: 18,
  .twoLamps: 19,
  .longDivision: 20,
  .signalFires: 21,
  .whiteRoom: 22,
};

/// The cards of page [name].
List<PlacedPart> _cards(String name, Size screen) => [
  for (final drawn
      in approvedCards
          .singleWhere((page) => page.page == name && page.screen == screen)
          .cards((picture) => Cover(_numbers[picture]!)))
    atOwnHeight(drawn.at, drawn.card),
];

/// The first album at [at]. The [seed] turns it about as the approved page
/// does. Under it are the plates of that page, with their [reach].
PlacedPart _large(Rect at, {required int seed, double? reach}) {
  final cover = ItemCover(seed: seed, child: const Cover(0));
  return (
    at: at,
    part: reach == null ? cover : CoverPlates(reach: reach, child: cover),
  );
}

final _pages = <_Page>[
  (
    name: 'albums',
    screen: _compact,
    parts: _cards('albums', _compact),
    dark: [
      (at: const Rect.fromLTWH(32, 290, 20, 20), brightness: 50.7),
      (at: const Rect.fromLTWH(110, 296, 12, 24), brightness: 54.3),
    ],
  ),
  (
    name: 'albums',
    screen: _wide,
    parts: _cards('albums', _wide),
    dark: [
      (at: const Rect.fromLTWH(55, 198, 16, 16), brightness: 50.9),
      (at: const Rect.fromLTWH(120, 204, 10, 20), brightness: 56.3),
    ],
  ),
  (
    name: 'album',
    screen: _compact,
    parts: [_large(const Rect.fromLTWH(18, 58, 354, 354), seed: 25)],
    dark: [
      (at: const Rect.fromLTWH(30, 75, 100, 30), brightness: 45.6),
      (at: const Rect.fromLTWH(30, 295, 320, 100), brightness: 57.1),
    ],
  ),
  (
    name: 'album',
    screen: _wide,
    parts: [
      _large(const Rect.fromLTWH(60, 136, 336, 336), seed: 13, reach: 0.9),
    ],
    dark: [(at: const Rect.fromLTWH(72, 150, 90, 28), brightness: 46.4)],
  ),
  (
    // Beside the docked queue.
    name: 'album_docked',
    screen: _wide,
    parts: [
      _large(const Rect.fromLTWH(60, 136, 236, 236), seed: 13, reach: 0.9),
    ],
    dark: [
      (at: const Rect.fromLTWH(70, 148, 80, 22), brightness: 47),
      (at: const Rect.fromLTWH(76, 296, 200, 60), brightness: 55),
    ],
  ),
  (
    name: 'home',
    screen: _compact,
    parts: [
      _large(const Rect.fromLTWH(26, 146, 136, 136), seed: 4, reach: 0.42),
      ..._cards('home', _compact),
    ],
    dark: [
      (at: const Rect.fromLTWH(34, 156, 50, 14), brightness: 48.4),
      (at: const Rect.fromLTWH(36, 232, 110, 40), brightness: 56.3),
    ],
  ),
  (
    name: 'home',
    screen: _wide,
    parts: [
      _large(const Rect.fromLTWH(64, 100, 236, 236), seed: 23, reach: 0.8),
      ..._cards('home', _wide),
    ],
    dark: [
      (at: const Rect.fromLTWH(74, 112, 80, 22), brightness: 47.1),
      (at: const Rect.fromLTWH(80, 260, 200, 60), brightness: 55.3),
    ],
  ),
  (
    name: 'player',
    screen: _compact,
    parts: [
      _large(const Rect.fromLTWH(97, 54, 196, 196), seed: 13, reach: 0.5),
    ],
    dark: [
      (at: const Rect.fromLTWH(110, 66, 60, 16), brightness: 47.2),
      (at: const Rect.fromLTWH(110, 180, 170, 60), brightness: 56.1),
    ],
  ),
  (
    name: 'player',
    screen: _wide,
    parts: [
      _large(const Rect.fromLTWH(72, 104, 380, 380), seed: 27, reach: 1.1),
    ],
    dark: [
      (at: const Rect.fromLTWH(90, 120, 100, 30), brightness: 45.9),
      (at: const Rect.fromLTWH(90, 360, 340, 110), brightness: 58.1),
    ],
  ),
];

void main() {
  setUpAll(loadAppFonts);

  _pageTests();
  _brightnessTests();
  _kindTests();
}

void _pageTests() {
  for (final page in _pages) {
    for (final theme in osmlThemes.keys) {
      testWidgets('the covers held on the ${page.name} page at '
          '${page.screen.width.round()} are printed no darker than the '
          'approved ones, $theme', (tester) async {
        await _draw(
          tester,
          page,
          theme: theme,
          name: 'pasted_${page.name}',
          isAsApproved: (brightness) => greaterThan(0.9 * brightness),
        );
      });
    }
  }
}

void _brightnessTests() {
  for (final page in _pages) {
    testWidgets('toned down as the approved ones are, the covers held on the '
        '${page.name} page at ${page.screen.width.round()} have dark parts as '
        'bright as those', (tester) async {
      await _draw(
        tester,
        page,
        theme: 'dark',
        name: 'toned_down_${page.name}',
        prints: _tonedDown,
        isAsApproved: (brightness) => closeTo(brightness, brightness / 10),
      );
    });
  }
}

/// Prints as the approved pages do: with a wash of 0.26 where the full colours
/// have one of 0.32, and with the ink a little greyer and darker.
Future<Uint8List> _tonedDown(CoverDrawing drawing, CoverPrintJob job) async {
  final pixels = drawing(job);
  for (var at = 0; at < pixels.length; at += 4) {
    final cover = pixels[at + 3] / 255;
    if (cover == 0) continue;
    // Above the strongest wash there is ink on it, which lets as much of the
    // wash through as before.
    final toned = cover <= 0.32
        ? cover * 0.26 / 0.32
        : max(0.26, 1 - (1 - cover) * 1.066);
    final [r, g, b] = [
      for (var part = 0; part < 3; part++) pixels[at + part] / 255 / cover,
    ];
    final grey = 0.2126 * r + 0.7152 * g + 0.0722 * b;
    for (final (part, (ink, least)) in [
      (r, 0.012),
      (g, 0.008),
      (b, 0.016),
    ].indexed) {
      final muted = (ink + (grey - ink) * 0.22) * 0.9 + least;
      pixels[at + part] = (muted.clamp(0, 1) * toned * 255).round();
    }
    pixels[at + 3] = (toned * 255).round();
  }
  return pixels;
}

/// Draws the covers of [page] and expects each of its dark parts to be as
/// bright as [isAsApproved] says.
Future<void> _draw(
  WidgetTester tester,
  _Page page, {
  required String theme,
  required String name,
  CoverPrintRunner prints = printHere,
  required Matcher Function(double brightness) isAsApproved,
}) async => _capture(
  tester,
  await approvedCovers(tester, _numbers.values.toSet()),
  page.parts,
  name: name,
  screen: page.screen,
  theme: theme,
  prints: prints,
  untilShown: () => untilEveryPicture(tester),
  check: (pixels) {
    for (final (:at, :brightness) in page.dark) {
      expect(
        _brightnessOf(pixels, at),
        isAsApproved(brightness),
        reason: 'the dark part at $at',
      );
    }
  },
);

Future<void> _capture(
  WidgetTester tester,
  FakeCovers covers,
  List<PlacedPart> parts, {
  required String name,
  required Size screen,
  required String theme,
  CoverPrintRunner prints = printHere,
  required Future<void> Function() untilShown,
  required void Function(PaintedPixels pixels) check,
}) async {
  final offline = TestOffline(false);
  await captureRenders(
    tester,
    page: name,
    state: theme,
    widths: [screen.width],
    height: screen.height,
    builder: (_) => osmlApp(
      osmlThemes[theme]!,
      CoverScope(
        covers: covers,
        offline: offline,
        style: .asciiFullColor,
        prints: prints,
        child: OsmlLayoutBuilder(
          builder: (_, _) => Stack(
            children: [
              for (final (:at, :part) in parts)
                Positioned.fromRect(rect: at, child: part),
            ],
          ),
        ),
      ),
    ),
    beforeCapture: (tester) async {
      await untilShown();
      expect(tester.takeException(), isNull);
      check(await PaintedPixels.of(tester, find.byType(RepaintBoundary)));
    },
  );
}

/// The album [number] in [style], held as a card and a row hold it.
Widget _held(
  int? number, {
  CoverShape shape = .square,
  CoverStyle style = .asciiFullColor,
}) => ProviderScope(
  overrides: [coverStyleProvider.overrideWithValue(style)],
  child: ItemCover(
    shape: shape,
    seed: 13,
    child: Cover(number, shape: shape),
  ),
);

/// A cover that never arrives.
const _loading = 99;

/// Every kind of cover: printed, in a row, round, as the plain picture, while
/// it loads and without a picture.
List<PlacedPart> _kinds() => [
  (at: const Rect.fromLTWH(30, 30, 150, 150), part: _held(0)),
  (at: const Rect.fromLTWH(265, 85, 40, 40), part: _held(0)),
  (at: const Rect.fromLTWH(30, 230, 150, 150), part: _held(0, shape: .round)),
  (at: const Rect.fromLTWH(210, 230, 150, 150), part: _held(0, style: .plain)),
  (at: const Rect.fromLTWH(30, 430, 150, 150), part: _held(_loading)),
  (at: const Rect.fromLTWH(210, 430, 150, 150), part: _held(null)),
];

void _kindTests() {
  for (final screen in [_compact, _wide]) {
    for (final theme in osmlThemes.keys) {
      testWidgets('of every kind of cover only a printed one of a card is '
          'printed lighter, ${screen.width.round()}, $theme', (tester) async {
        final covers = await approvedCovers(tester, {0});
        await _capture(
          tester,
          covers,
          _kinds(),
          name: 'pasted_kinds',
          screen: screen,
          theme: theme,
          untilShown: () => runAsyncUntil(
            tester,
            () => find.byType(RawImage).evaluate().length == 4,
            reason: 'the four pictures that arrive',
          ),
          check: (pixels) {
            // The sea of the same picture on each.
            double seaOf(Rect cover) => _brightnessOf(
              pixels,
              Rect.fromLTWH(
                cover.left + cover.width * 0.35,
                cover.top + cover.height * 0.75,
                cover.width * 0.3,
                cover.height * 0.15,
              ),
            );
            final [printed, inRow, round, ...] = [
              for (final (:at, part: _) in _kinds()) seaOf(at),
            ];
            expect(printed, greaterThan(50));
            expect(inRow, lessThan(40));
            expect(round, lessThan(40));
          },
        );
      });
    }
  }
}

/// How bright [area] is on average, from 0 to 255.
double _brightnessOf(PaintedPixels pixels, Rect area) {
  var sum = 0.0;
  var count = 0;
  for (final (at: _, :color) in pixels.pixelsIn(area)) {
    sum += (color.r + color.g + color.b) / 3;
    count++;
  }
  return 255 * sum / count;
}
