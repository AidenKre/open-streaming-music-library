import 'dart:ui';

import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'covered_page_sample.dart';
import 'sample_pictures.dart';

/// The approved Home on compact, above its bar.
const homeOnCompact = SamplePage(
  frames: [
    Rect.fromLTWH(174, 6, 128, 44),
    Rect.fromLTWH(14, 58, 362, 44),
    Rect.fromLTWH(182, 350, 188, 44),
    Rect.fromLTWH(18, 412, 212, 44),
  ],
  fills: [
    (Rect.fromLTWH(16, 11.6, 24, 30), .text),
    (Rect.fromLTWH(43, 13.6, 24, 30), .secondInk),
    (Rect.fromLTWH(97, 13.6, 24, 30), .firstInk),
    (Rect.fromLTWH(310, 6, 64, 44), .text),
    (Rect.fromLTWH(18, 330, 354, 2), .border),
    (Rect.fromLTWH(18, 328, 152, 5), .firstInk),
    (Rect.fromLTWH(20, 350, 150, 44), .text),
  ],
  smudges: [Rect.fromLTWH(312, 142, 66, 82)],
  plates: [
    (Rect.fromLTWH(7.1, 150.6, 152, 152), .secondInkPlate),
    (Rect.fromLTWH(30.6, 147.2, 152, 152), .firstInkPlate),
  ],
  covers: [
    (Rect.fromLTWH(19, 139, 150, 150), .saltAndSignal),
    (Rect.fromLTWH(22, 494, 166, 166), .nightGlass),
    (Rect.fromLTWH(202, 494, 166, 166), .lowTideHymns),
  ],
  tapes: [
    Rect.fromLTWH(61, 138, 55, 14),
    Rect.fromLTWH(58, 486, 64, 14),
    Rect.fromLTWH(260, 486, 64, 14),
  ],
  onCovers: SamplePage(
    fills: [
      (Rect.fromLTWH(140, 612, 44, 44), .textMuted),
      (Rect.fromLTWH(320, 612, 44, 44), .textMuted),
    ],
    words: [
      ('|>', Offset(153, 624), .title, .textInverse),
      ('|>', Offset(333, 624), .title, .textInverse),
    ],
  ),
  words: [
    ('O', Offset(18.5, 10.5), .displaySmall, .textInverse),
    ('S', Offset(45.5, 12.5), .displaySmall, .textInverse),
    ('M', Offset(72.5, 10.5), .displaySmall, .text),
    ('L', Offset(99.5, 12.5), .displaySmall, .textInverse),
    ('=o= SETTINGS', Offset(183.3, 19), .detail, .textMuted),
    ('(!) 3', Offset(320.2, 19), .detail, .textInverse),
    (r'o\', Offset(34, 71), .body, .textMuted),
    ('Search music', Offset(60, 71), .body, .textMuted),
    ('NOW PLAYING  ·  1:48 OF 4:12', Offset(20, 116), .detail, .secondInk),
    ('NIGHT', Offset(196, 138.8), .display, .text),
    ('DRIVE', Offset(196, 180.8), .display, .text),
    ('Mira Velde', Offset(198, 238), .body, .text),
    ('Salt and Signal', Offset(198, 258), .detail, .textMuted),
    (
      'From album: Salt and Signal  ·  shuffled',
      Offset(22, 298),
      .detail,
      .textMuted,
    ),
    ('|| PAUSE', Offset(58.6, 363), .detail, .textInverse),
    ('^ OPEN PLAYER', Offset(215.6, 363), .detail, .text),
    ('>x> SHUFFLE LIBRARY', Offset(36.4, 425), .detail, .text),
    ('219 tracks', Offset(292, 417), .detail, .textMuted),
    ('23 albums', Offset(300, 435), .detail, .textMuted),
    ('RECENTLY PLAYED', Offset(18, 460.1), .headingCompact, .text),
    ('See all >', Offset(291, 462), .body, .textMuted),
    ('Night Glass', Offset(20, 672), .body, .text),
    ('Mira Velde', Offset(20, 691), .detail, .textMuted),
    ('Low Tide Hymns', Offset(200, 672), .body, .text),
    ('The Quiet Engines', Offset(200, 691), .detail, .textMuted),
  ],
);

/// What stands on the approved Home on wide with the queue as without it: the
/// head of the page, the music that plays and three of the albums.
const _wideFrames = [
  Rect.fromLTWH(849, 8, 201, 44),
  Rect.fromLTWH(516, 260, 176, 44),
  Rect.fromLTWH(352, 346, 147, 44),
];
const _wideFills = <(Rect, OsmlColor)>[
  (Rect.fromLTWH(40, 16, 24, 30), .text),
  (Rect.fromLTWH(67, 18, 24, 30), .secondInk),
  (Rect.fromLTWH(121, 18, 24, 30), .firstInk),
  (Rect.fromLTWH(168, 18, 55, 28), .text),
  (Rect.fromLTWH(753, 8, 84, 44), .text),
  (Rect.fromLTWH(352, 238, 420, 2), .border),
  (Rect.fromLTWH(352, 236, 180, 5), .firstInk),
  (Rect.fromLTWH(352, 260, 150, 44), .text),
  (Rect.fromLTWH(513, 346, 155, 44), .panel),
];
const _wideSmudges = [Rect.fromLTWH(714, 260, 134, 124)];
const _widePlates = <(Rect, OsmlColor)>[
  (Rect.fromLTWH(35.2, 116, 252, 252), .secondInkPlate),
  (Rect.fromLTWH(80, 109.6, 252, 252), .firstInkPlate),
];
const _wideCovers = <(Rect, SamplePicture)>[
  (Rect.fromLTWH(57, 93, 250, 250), .saltAndSignal),
  (Rect.fromLTWH(59, 439, 132, 132), .saltAndSignal),
  (Rect.fromLTWH(223, 439, 132, 132), .nightGlass),
  (Rect.fromLTWH(387, 439, 132, 132), .lowTideHymns),
];
const _wideTapes = [Rect.fromLTWH(141, 92, 64, 14)];

/// The play buttons of the three albums, and the label on the first, which
/// plays.
const _wideFillsOnCovers = <(Rect, OsmlColor)>[
  (Rect.fromLTWH(61, 454, 74, 18), .text),
  (Rect.fromLTWH(140, 520, 44, 44), .textMuted),
  (Rect.fromLTWH(304, 520, 44, 44), .textMuted),
  (Rect.fromLTWH(468, 520, 44, 44), .textMuted),
];
const _wideWordsOnCovers = <SampleWords>[
  ('PLAYING', Offset(65, 455), .detail, .textInverse),
  ('||', Offset(153, 532), .title, .textInverse),
  ('|>', Offset(317, 532), .title, .textInverse),
  ('|>', Offset(481, 532), .title, .textInverse),
];
const _wideWords = <SampleWords>[
  ('O', Offset(42.5, 14.5), .displaySmall, .textInverse),
  ('S', Offset(69.5, 16.5), .displaySmall, .textInverse),
  ('M', Offset(96.5, 14.5), .displaySmall, .text),
  ('L', Offset(123.5, 16.5), .displaySmall, .textInverse),
  ('Home', Offset(176, 21), .body, .textInverse),
  ('Library', Offset(248, 21), .body, .textMuted),
  ('Search', Offset(348.5, 21), .body, .textMuted),
  ('Settings', Offset(439.5, 21), .body, .textMuted),
  ('(!) 3', Offset(773, 21), .detail, .textInverse),
  ('>x> SHUFFLE LIBRARY', Offset(861.8, 21), .detail, .text),
  ('online', Offset(1084, 22), .body, .success),
  ('219 tracks', Offset(1150, 22), .body, .textMuted),
  ('Salt and Signal  ·  2019', Offset(66, 372), .detail, .textMuted),
  ('NOW PLAYING  ·  1:48 OF 4:12', Offset(354, 104), .detail, .secondInk),
  ('NIGHT DRIVE', Offset(352, 117.5), .displayLarge, .text),
  ('Mira Velde', Offset(354, 184), .title, .text),
  (
    'From album: Salt and Signal  ·  shuffled',
    Offset(354, 207),
    .detail,
    .textMuted,
  ),
  ('|| PAUSE', Offset(390.6, 273), .detail, .textInverse),
  ('^ OPEN PLAYER', Offset(543.6, 273), .detail, .text),
  (
    'Next: Glass Harbour  ·  Halcyon Pier',
    Offset(354, 322),
    .detail,
    .textMuted,
  ),
  ('[o] GO TO ALBUM', Offset(364, 359), .label, .text),
  ('(@) GO TO ARTIST', Offset(525, 359), .label, .text),
  ('RECENTLY PLAYED', Offset(64, 400.7), .heading, .text),
  ('Salt and Signal', Offset(64, 576), .body, .text),
  ('Mira Velde', Offset(64, 595), .detail, .textMuted),
  ('Night Glass', Offset(228, 576), .body, .text),
  ('Mira Velde', Offset(228, 595), .detail, .textMuted),
  ('Low Tide Hymns', Offset(392, 576), .body, .text),
  ('The Quiet Engines', Offset(392, 595), .detail, .textMuted),
];

/// The approved Home on wide, above its bar.
const homeOnWide = SamplePage(
  frames: [..._wideFrames, Rect.fromLTWH(880, 94, 336, 44)],
  fills: [
    ..._wideFills,
    (Rect.fromLTWH(1172, 190, 44, 44), .textMuted),
    (Rect.fromLTWH(1172, 244, 44, 44), .textMuted),
    (Rect.fromLTWH(1172, 298, 44, 44), .textMuted),
    (Rect.fromLTWH(1172, 352, 44, 44), .textMuted),
  ],
  smudges: _wideSmudges,
  plates: _widePlates,
  covers: [
    ..._wideCovers,
    (Rect.fromLTWH(880, 192, 40, 40), .whiteRoom),
    (Rect.fromLTWH(880, 246, 40, 40), .signalFires),
    (Rect.fromLTWH(880, 300, 40, 40), .longDivision),
    (Rect.fromLTWH(880, 354, 40, 40), .twoLamps),
    (Rect.fromLTWH(551, 439, 132, 132), .cinderRoad),
    (Rect.fromLTWH(715, 439, 132, 132), .harbourLights),
  ],
  tapes: _wideTapes,
  onCovers: SamplePage(
    fills: [
      ..._wideFillsOnCovers,
      (Rect.fromLTWH(632, 520, 44, 44), .textMuted),
      (Rect.fromLTWH(796, 520, 44, 44), .textMuted),
    ],
    words: [
      ..._wideWordsOnCovers,
      ('|>', Offset(645, 532), .title, .textInverse),
      ('|>', Offset(809, 532), .title, .textInverse),
    ],
  ),
  words: [
    ..._wideWords,
    (r'o\ Search artists, albums, tracks', Offset(899, 107), .body, .textMuted),
    ('RECENTLY ADDED', Offset(882, 158), .detail, .firstInk),
    ('See all  >', Offset(1126, 157), .body, .textMuted),
    ('White Room', Offset(930, 194), .body, .text),
    ('Mira Velde · today', Offset(930, 213), .detail, .textMuted),
    ('Signal Fires', Offset(930, 248), .body, .text),
    ('Halcyon Pier · yesterday', Offset(930, 267), .detail, .textMuted),
    ('Long Division', Offset(930, 302), .body, .text),
    ('The Quiet Engines · Friday', Offset(930, 321), .detail, .textMuted),
    ('Two Lamps', Offset(930, 356), .body, .text),
    ('Lantern Coast · last week', Offset(930, 375), .detail, .textMuted),
    ('|>', Offset(1185, 202), .title, .textInverse),
    ('|>', Offset(1185, 256), .title, .textInverse),
    ('|>', Offset(1185, 310), .title, .textInverse),
    ('|>', Offset(1185, 364), .title, .textInverse),
    ('SHORTCUTS', Offset(882, 412), .detail, .firstInk),
    ('Downloaded 70', Offset(882, 454), .body, .text),
    ('Uploads 7', Offset(882, 498), .body, .text),
    ('Possible duplicates 2', Offset(882, 542), .body, .text),
    ('>', Offset(1207, 454), .body, .textMuted),
    ('>', Offset(1207, 498), .body, .textMuted),
    ('>', Offset(1207, 542), .body, .textMuted),
    ('See all  >', Offset(762, 408), .body, .textMuted),
    ('Cinder Road', Offset(556, 576), .body, .text),
    ('Oda Brink', Offset(556, 595), .detail, .textMuted),
    ('Harbour Lights', Offset(720, 576), .body, .text),
    ('Halcyon Pier', Offset(720, 595), .detail, .textMuted),
  ],
);

/// The approved Home on wide with the queue docked at its right, a panel with a
/// ground of its own down to the bar.
final homeOnWideWithQueue = SamplePage(
  frames: [
    ..._wideFrames,
    Rect.fromLTWH(556, 404, 284, 42),
    Rect.fromLTWH(1158.6, 254, 81.4, 44),
  ],
  fills: [..._wideFills, (Rect.fromLTRB(866, 66, 1280, 738), .panelAlt)],
  smudges: _wideSmudges,
  plates: _widePlates,
  covers: [
    ..._wideCovers,
    (Rect.fromLTWH(898, 196, 44, 44), .saltAndSignal),
    (Rect.fromLTWH(920, 304, 40, 40), .glassHarbour),
    (Rect.fromLTWH(920, 348, 40, 40), .lowTideHymns),
    (Rect.fromLTWH(920, 392, 40, 40), .paperOrchard),
    (Rect.fromLTWH(920, 436, 40, 40), .lowTideHymns),
    (Rect.fromLTWH(920, 480, 40, 40), .cinderRoad),
    (Rect.fromLTWH(920, 568, 40, 40), .saltAndSignal),
    (Rect.fromLTWH(920, 612, 40, 40), .saltAndSignal),
  ],
  tapes: _wideTapes,
  onCovers: const SamplePage(
    fills: _wideFillsOnCovers,
    words: _wideWordsOnCovers,
  ),
  words: [
    ..._wideWords,
    ('See all  >', Offset(422, 408), .body, .textMuted),
    (r'o\ Search music', Offset(575, 416), .body, .textMuted),
    ('SHORTCUTS', Offset(558, 470), .detail, .firstInk),
    ('Recently added', Offset(558, 512), .body, .text),
    ('Downloaded 70', Offset(558, 556), .body, .text),
    ('Uploads 7', Offset(558, 600), .body, .text),
    ('Possible duplicates 2', Offset(558, 644), .body, .text),
    ('>', Offset(831, 512), .body, .textMuted),
    ('>', Offset(831, 556), .body, .textMuted),
    ('>', Offset(831, 600), .body, .textMuted),
    ('>', Offset(831, 644), .body, .textMuted),
    ('QUEUE', Offset(900, 86.8), .displaySmall, .text),
    ('Hide  >>', Offset(1168, 100), .body, .firstInk),
    ('7 tracks  ·  28 min', Offset(900, 138), .detail, .textMuted),
    ('NOW PLAYING', Offset(900, 174), .detail, .secondInk),
    ('Night Drive', Offset(952, 199), .body, .text),
    ('Mira Velde', Offset(952, 219), .detail, .textMuted),
    ('1:48 / 4:12', Offset(1141, 208), .body, .textMuted),
    ('ADDED BY YOU (5)', Offset(900, 268), .detail, .firstInk),
    ('x CLEAR', Offset(1170.6, 267), .label, .text),
    for (final (index, track) in sampleLibrary.addedByListener.indexed)
      ..._queuedWords(track, index + 1, top: 306.0 + 44 * index),
    (
      'FROM SALT AND SIGNAL · SHUFFLED (2)',
      const Offset(900, 540),
      .detail,
      .secondInk,
    ),
    for (final (index, track) in sampleLibrary.restOfAlbum.indexed)
      ..._queuedWords(
        track,
        sampleLibrary.addedByListener.length + index + 1,
        top: 570.0 + 44 * index,
      ),
  ],
);

/// The row of [track], the one of [number] in the queue.
List<SampleWords> _queuedWords(
  TrackUI track,
  int number, {
  required double top,
}) => [
  (
    '$number',
    Offset(900, top + 9),
    .body,
    number == 1 ? .firstInk : .textMuted,
  ),
  (track.title!, Offset(970, top), .body, .text),
  (track.artist!, Offset(970, top + 19), .detail, .textMuted),
  ('${track.formattedDuration}  x', Offset(1170, top + 9), .body, .textMuted),
];

/// The approved Sign in on compact, where nothing covers the page.
const signInOnCompact = SamplePage(
  frames: [
    Rect.fromLTWH(16, 254, 358, 48),
    Rect.fromLTWH(16, 348, 358, 48),
    Rect.fromLTWH(16, 442, 358, 48),
  ],
  fills: [
    (Rect.fromLTWH(143, 63.6, 24, 30), .text),
    (Rect.fromLTWH(170, 65.6, 24, 30), .secondInk),
    (Rect.fromLTWH(224, 65.6, 24, 30), .firstInk),
    (Rect.fromLTWH(16, 348, 358, 48), .panel),
    (Rect.fromLTWH(72, 361, 9, 22), .text),
    (Rect.fromLTWH(16, 526, 358, 48), .text),
  ],
  words: [
    ('O', Offset(145.5, 62.5), .displaySmall, .textInverse),
    ('S', Offset(172.5, 64.5), .displaySmall, .textInverse),
    ('M', Offset(199.5, 62.5), .displaySmall, .text),
    ('L', Offset(226.5, 64.5), .displaySmall, .textInverse),
    ('SIGN IN', Offset(132.8, 126.8), .display, .text),
    ('SERVER', Offset(18, 232), .detail, .textMuted),
    ('music.example.net', Offset(32, 269), .body, .text),
    ('USERNAME', Offset(18, 326), .detail, .firstInk),
    ('mira', Offset(32, 363), .body, .text),
    ('PASSWORD', Offset(18, 420), .detail, .textMuted),
    ('***********', Offset(32, 457), .body, .text),
    ('SIGN IN', Offset(162.1, 541), .detail, .textInverse),
    ('music.example.net', Offset(127, 792), .detail, .textMuted),
  ],
);

/// The approved Sign in on wide, on an opaque card.
const signInOnWide = SamplePage(
  frames: [
    Rect.fromLTWH(416, 322, 448, 48),
    Rect.fromLTWH(416, 416, 448, 48),
    Rect.fromLTWH(416, 510, 448, 48),
  ],
  fills: [
    (Rect.fromLTWH(380, 90, 520, 600), .panelAlt),
    (Rect.fromLTWH(588, 133.6, 24, 30), .text),
    (Rect.fromLTWH(615, 135.6, 24, 30), .secondInk),
    (Rect.fromLTWH(669, 135.6, 24, 30), .firstInk),
    (Rect.fromLTWH(416, 416, 448, 48), .panel),
    (Rect.fromLTWH(472, 429, 9, 22), .text),
    (Rect.fromLTWH(416, 594, 448, 48), .text),
  ],
  words: [
    ('O', Offset(590.5, 132.5), .displaySmall, .textInverse),
    ('S', Offset(617.5, 134.5), .displaySmall, .textInverse),
    ('M', Offset(644.5, 132.5), .displaySmall, .text),
    ('L', Offset(671.5, 134.5), .displaySmall, .textInverse),
    ('SIGN IN', Offset(568.5, 194.8), .display, .text),
    ('SERVER', Offset(418, 300), .detail, .textMuted),
    ('music.example.net', Offset(432, 337), .body, .text),
    ('USERNAME', Offset(418, 394), .detail, .firstInk),
    ('mira', Offset(432, 431), .body, .text),
    ('PASSWORD', Offset(418, 488), .detail, .textMuted),
    ('***********', Offset(432, 525), .body, .text),
    ('SIGN IN', Offset(607.1, 609), .detail, .textInverse),
    ('Server  music.example.net', Offset(540, 670), .detail, .textMuted),
  ],
);
