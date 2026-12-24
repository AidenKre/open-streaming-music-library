// Printed covers as an approved page holds them: on cards, and the large ones
// of the album page, of Home and of the player.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/cover_plates.dart';
import 'package:frontend/ui/design/layout.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/painted_pixels.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/test_offline.dart';
import '../design/approved_places.dart';
import '../design/sample_pictures.dart';
import 'approved_cards.dart';
import 'cover_stage.dart';

const _compact = Size(390, 844);
const _wide = Size(1280, 800);

/// A dark part of a cover and how bright the approved page has it on average,
/// from 0 to 255. Both themes have it alike.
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

  for (final page in _pages) {
    for (final theme in osmlThemes.keys) {
      testWidgets('the covers held on the ${page.name} page at '
          '${page.screen.width.round()} are printed as light as the approved '
          'ones, $theme', (tester) async {
        await _draw(tester, page, theme: theme);
      });
    }
  }
}

Future<void> _draw(
  WidgetTester tester,
  _Page page, {
  required String theme,
}) async {
  final covers = await approvedCovers(tester, _numbers.values.toSet());
  final offline = TestOffline(false);
  await captureRenders(
    tester,
    page: 'pasted_${page.name}',
    state: theme,
    widths: [page.screen.width],
    height: page.screen.height,
    builder: (_) => osmlApp(
      osmlThemes[theme]!,
      CoverScope(
        covers: covers,
        offline: offline,
        style: .asciiFullColor,
        child: OsmlLayoutBuilder(
          builder: (_, _) => Stack(
            children: [
              for (final (:at, :part) in page.parts)
                Positioned.fromRect(rect: at, child: part),
            ],
          ),
        ),
      ),
    ),
    beforeCapture: (tester) async {
      await untilEveryPicture(tester);
      expect(tester.takeException(), isNull);

      final pixels = await PaintedPixels.of(
        tester,
        find.byType(RepaintBoundary),
      );
      for (final (:at, :brightness) in page.dark) {
        expect(
          _brightnessOf(pixels, at),
          closeTo(brightness, brightness / 10),
          reason: 'the dark part at $at',
        );
      }
    },
  );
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
