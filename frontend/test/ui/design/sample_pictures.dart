import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'cover_motifs.dart';

/// Gives the widget that shows a picture.
typedef PictureOf = Widget Function(SamplePicture picture);

/// The pictures that are on the approved pages. Each has a simple stand-in, 100
/// by 100, in the colours and the shape it has there.
enum SamplePicture {
  saltAndSignal(_paintMoon),
  glassHarbour(_paintLattice),
  lowTideHymns(_paintRays),
  paperOrchard(_paintWaves),
  cinderRoad(_paintRings),
  whiteRoom(_paintWideRays),
  lanternCoast(_paintSun),
  signalDrift(_paintSplit),
  quietHours(_paintStripes),
  paperHearts(_paintWideRings),
  signalFires(_paintMountains),
  twoLamps(_paintSquares),
  nightGlass(_paintCross),
  longDivision(_paintPeakedWaves),
  weatherReport(_paintBrightStripes),
  ferrySongs(_paintThickRings),
  greyWeather(_paintPinkDisc),
  northboundLight(_paintPinkSplit),
  lampRow(_paintGreenRays),
  tidalGlass(_paintRedMountains),
  paleLight(_paintGreenCross),
  harbourLights(_paintBlueWaves),
  hollowSeason(_paintGreenMountains),

  // Of the artists.
  halcyonPier(_paintBlocks),
  miraVelde(_paintOliveSplit),
  odaBrink(_paintRedStripes),
  theQuietEngines(_paintDarkRings),
  tesselGrey(_paintYellowWaves);

  const SamplePicture(this._paint);

  final void Function(Canvas canvas) _paint;
}

/// The stand-in for [picture], for as long as the test runs.
ui.Image sampleCover([SamplePicture picture = .saltAndSignal]) {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..clipRect(_coverArea);
  picture._paint(canvas);
  final recording = recorder.endRecording();
  final image = recording.toImageSync(100, 100);
  recording.dispose();
  addTearDown(image.dispose);
  return image;
}

/// Shows the stand-in for [picture]. It is made once the test runs.
Widget samplePicture(SamplePicture picture) => Builder(
  builder: (_) => RawImage(image: sampleCover(picture), fit: BoxFit.fill),
);

const _coverArea = Rect.fromLTWH(0, 0, 100, 100);

/// A pale moon before a yellow band, with a lighter band of sky above it.
void _paintMoon(Canvas canvas) => drawDiscBeforeBands(
  canvas,
  ground: const Color(0xFF28223C),
  sky: const Color(0xFF40346A),
  band: const Color(0xFFD6BA79),
  disc: const Color(0xFFCDE3C2),
);

/// The same in ice blue before a plum sky.
void _paintSun(Canvas canvas) => drawDiscBeforeBands(
  canvas,
  ground: const Color(0xFF1D0C18),
  sky: const Color(0xFF5C2450),
  band: const Color(0xFFD8AA5E),
  disc: const Color(0xFFB8DDE3),
);

/// A pink disc over a dark green sea.
void _paintPinkDisc(Canvas canvas) => drawDiscBeforeBands(
  canvas,
  ground: const Color(0xFF2A2E3A),
  sky: const Color(0xFF47714E),
  band: const Color(0xFF6C94C4),
  disc: const Color(0xFFD9B7D0),
  sea: const Color(0xFF34483F),
);

/// A pink disc on green stripes that cross blue ones.
void _paintLattice(Canvas canvas) => drawDiscOnStripes(
  canvas,
  ground: const Color(0xFF252A24),
  falling: (
    ink: const Color(0xFF5E7A3A),
    width: 12,
    from: [for (var x = -80.0; x <= 100; x += 40) x],
  ),
  rising: (
    ink: const Color(0xFF4A6388),
    width: 7,
    from: [for (var x = 0.0; x <= 200; x += 31) x],
  ),
  disc: const Color(0xFFE3B9D3),
);

/// A lilac disc on olive stripes that cross wider spaced blue ones.
void _paintStripes(Canvas canvas) => drawDiscOnStripes(
  canvas,
  ground: const Color(0xFF1C1C16),
  falling: (
    ink: const Color(0xFF6E6633),
    width: 14,
    from: [for (var x = -70.0; x <= 100; x += 40) x],
  ),
  rising: (
    ink: const Color(0xFF4F6C9C),
    width: 9,
    from: [for (var x = 6.0; x <= 200; x += 37) x],
  ),
  disc: const Color(0xFFC8B3D6),
);

/// A pale blue disc on dark red stripes that cross bright green ones.
void _paintBrightStripes(Canvas canvas) => drawDiscOnStripes(
  canvas,
  ground: const Color(0xFF35212F),
  falling: (
    ink: const Color(0xFF6E3A48),
    width: 14,
    from: [for (var x = -70.0; x <= 100; x += 40) x],
  ),
  rising: (
    ink: const Color(0xFFA2D27A),
    width: 9.5,
    from: [for (var x = 7.0; x <= 200; x += 40.5) x],
  ),
  disc: const Color(0xFFBCCFE2),
);

/// A cream disc on dark turquoise stripes that cross red ones.
void _paintRedStripes(Canvas canvas) => drawDiscOnStripes(
  canvas,
  ground: const Color(0xFF10171B),
  falling: (
    ink: const Color(0xFF284A56),
    width: 14,
    from: [for (var x = -70.0; x <= 100; x += 40) x],
  ),
  rising: (
    ink: const Color(0xFF8A4850),
    width: 9,
    from: [for (var x = 6.5; x <= 200; x += 39) x],
  ),
  disc: const Color(0xFFD2DABB),
);

/// Eight violet rays round a small pink disc.
void _paintRays(Canvas canvas) => drawRays(
  canvas,
  count: 8,
  ground: const Color(0xFF14201E),
  ray: const Color(0xFF7468CF),
  disc: const Color(0xFFD9B2A8),
);

/// Six pink rays round a small cream disc.
void _paintWideRays(Canvas canvas) => drawRays(
  canvas,
  count: 6,
  ground: const Color(0xFF20253A),
  ray: const Color(0xFFC463C8),
  disc: const Color(0xFFE9DFC0),
);

/// Five green rays round a small pale blue disc.
void _paintGreenRays(Canvas canvas) => drawRays(
  canvas,
  count: 5,
  ground: const Color(0xFF362838),
  ray: const Color(0xFF79CF8A),
  disc: const Color(0xFFBCD0E2),
);

/// Brown, green and lilac waves.
void _paintWaves(Canvas canvas) => drawWaves(
  canvas,
  ground: const Color(0xFF2C2315),
  inks: const (Color(0xFF80632E), Color(0xFF72CF69), Color(0xFFC7AEE0)),
);

/// Green, turquoise and lilac waves.
void _paintPeakedWaves(Canvas canvas) => drawWaves(
  canvas,
  ground: const Color(0xFF2B303A),
  inks: const (Color(0xFF55784A), Color(0xFF77D0D4), Color(0xFFD4B6DE)),
);

/// Green, blue and pink waves.
void _paintBlueWaves(Canvas canvas) => drawWaves(
  canvas,
  ground: const Color(0xFF261C28),
  inks: const (Color(0xFF3F7A48), Color(0xFF6076B0), Color(0xFFDDB2CC)),
);

/// Violet, yellow and mint waves.
void _paintYellowWaves(Canvas canvas) => drawWaves(
  canvas,
  ground: const Color(0xFF17161E),
  inks: const (Color(0xFF2C2244), Color(0xFFA29260), Color(0xFFBCD9BC)),
);

/// A mint ring round a red one.
void _paintRings(Canvas canvas) => drawRings(
  canvas,
  ground: const Color(0xFF2A1C46),
  rings: const [(37, 11, Color(0xFFB4DBC4)), (27, 9, Color(0xFFA0486A))],
);

/// A lilac ring round a turquoise and an olive one, and the last two again in
/// the corners.
void _paintWideRings(Canvas canvas) => drawRings(
  canvas,
  ground: const Color(0xFF1E1D16),
  rings: const [
    (15, 10, Color(0xFF55562B)),
    (25, 10, Color(0xFF76CDD2)),
    (35, 10, Color(0xFFC4AFD8)),
    (55, 10, Color(0xFF62632F)),
    (65, 10, Color(0xFF76CDD2)),
  ],
);

/// A pale blue ring round a yellow and a plum one.
void _paintThickRings(Canvas canvas) => drawRings(
  canvas,
  ground: const Color(0xFF35253A),
  rings: const [
    (21, 14, Color(0xFF6A3A5E)),
    (35, 14, Color(0xFFBDD37C)),
    (49, 14, Color(0xFFBACAE0)),
  ],
);

/// A pink ring round a violet and a dark green one.
void _paintDarkRings(Canvas canvas) => drawRings(
  canvas,
  ground: const Color(0xFF111B18),
  rings: const [
    (21, 14, Color(0xFF2C6048)),
    (35, 14, Color(0xFF3A3670)),
    (49, 14, Color(0xFFD4B1B6)),
  ],
);

/// A pale ring on violet beside yellow stripes.
void _paintSplit(Canvas canvas) => drawSplit(
  canvas,
  ground: const Color(0xFF14131A),
  left: const Color(0xFF241A40),
  stripes: const Color(0xFFCDBB72),
  pale: const Color(0xFFCADBB8),
);

/// A pink ring on turquoise beside magenta stripes.
void _paintPinkSplit(Canvas canvas) => drawSplit(
  canvas,
  ground: const Color(0xFF2A3040),
  left: const Color(0xFF467A72),
  stripes: const Color(0xFFB868AC),
  pale: const Color(0xFFDAB8BC),
);

/// A lilac ring on olive beside blue stripes.
void _paintOliveSplit(Canvas canvas) => drawSplit(
  canvas,
  ground: const Color(0xFF1C1E1C),
  left: const Color(0xFF6A6C38),
  stripes: const Color(0xFF5A7CB4),
  pale: const Color(0xFFD2B6DA),
  edge: 56,
);

/// A dark and a violet mountain under a pale moon in an orange sky.
void _paintMountains(Canvas canvas) => drawMountains(
  canvas,
  ground: const Color(0xFF5C2C74),
  sky: const Color(0xFFB07C4C),
  disc: const Color(0xFFBFE6DC),
  far: const Color(0xFF6A3688),
  near: const Color(0xFF30203E),
);

/// The same in a red sky.
void _paintRedMountains(Canvas canvas) => drawMountains(
  canvas,
  ground: const Color(0xFF52306C),
  sky: const Color(0xFF9A5A66),
  disc: const Color(0xFFBFE0CC),
  far: const Color(0xFF5F3677),
  near: const Color(0xFF30243E),
);

/// A dark and a green mountain under a pink moon in a violet sky.
void _paintGreenMountains(Canvas canvas) => drawMountains(
  canvas,
  ground: const Color(0xFF2E7A6C),
  sky: const Color(0xFF7850A4),
  disc: const Color(0xFFE6BCC0),
  far: const Color(0xFF348676),
  near: const Color(0xFF1C2E30),
);

/// A red hook, a red and a pale square on dark violet.
void _paintSquares(Canvas canvas) {
  const dark = Color(0xFF15101F);
  const violet = Color(0xFF2C1C48);
  const red = Color(0xFFA8505C);
  drawBlocks(canvas, const [
    [dark, dark, dark, violet],
    [red, red, dark, violet],
    [violet, red, violet, red],
    [red, violet, violet, Color(0xFFCDEBCB)],
  ]);
}

/// A pale cross between purple blocks.
void _paintCross(Canvas canvas) {
  const purple = Color(0xFF8A40A0);
  const dark = Color(0xFF1C2430);
  const pale = Color(0xFFE3C8C4);
  drawBlocks(canvas, const [
    [purple, dark, pale, dark],
    [purple, pale, pale, pale],
    [Color(0xFF2F5F55), purple, purple, dark],
    [purple, dark, pale, dark],
  ]);
}

/// A lilac cross between green and brown blocks.
void _paintGreenCross(Canvas canvas) {
  const green = Color(0xFF7ACB86);
  const dark = Color(0xFF301C20);
  const lilac = Color(0xFFBDB0DC);
  drawBlocks(canvas, const [
    [green, green, lilac, dark],
    [green, green, lilac, lilac],
    [green, dark, lilac, Color(0xFF6A3428)],
    [lilac, lilac, dark, lilac],
  ]);
}

/// Violet, pink and green blocks.
void _paintBlocks(Canvas canvas) {
  const violet = Color(0xFF4E4690);
  const dark = Color(0xFF101C12);
  const pink = Color(0xFFE3B9CB);
  const green = Color(0xFF347034);
  drawBlocks(canvas, const [
    [violet, dark, pink, dark],
    [green, dark, pink, violet],
    [pink, violet, green, violet],
    [dark, violet, violet, dark],
  ]);
}
