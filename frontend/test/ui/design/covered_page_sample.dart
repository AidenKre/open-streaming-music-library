import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/design/panel_route.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'panel_stage.dart';

/// One line, with the top left corner of its letters.
typedef SampleWords = (String words, Offset at, OsmlType step, OsmlColor color);

/// The words, boxes and covers of an approved page, where they stand on it, for
/// renders of what is drawn behind or over a page. The words are painted, so
/// that they are in no list of the places on a render.
class SamplePage {
  const SamplePage({
    this.frames = const [],
    this.fills = const [],
    this.smudges = const [],
    this.plates = const [],
    this.covers = const [],
    this.tapes = const [],
    required this.words,
  });

  final List<Rect> frames;
  final List<(Rect, OsmlColor)> fills;

  /// Round stains of the two print inks, one beside the other.
  final List<Rect> smudges;

  /// One-coloured prints behind the covers.
  final List<(Rect, OsmlColor)> plates;
  final List<Rect> covers;

  /// Strips of see-through tape that hold the covers.
  final List<Rect> tapes;
  final List<SampleWords> words;

  /// The part of the page that begins left of [x], and the part that begins
  /// there or right of it.
  ({SamplePage left, SamplePage right}) splitAt(double x) =>
      (left: _where((left) => left < x), right: _where((left) => left >= x));

  SamplePage _where(bool Function(double left) isIn) {
    List<Rect> rects(List<Rect> all) => [
      for (final rect in all)
        if (isIn(rect.left)) rect,
    ];
    List<(Rect, OsmlColor)> prints(List<(Rect, OsmlColor)> all) => [
      for (final print in all)
        if (isIn(print.$1.left)) print,
    ];
    return SamplePage(
      frames: rects(frames),
      fills: prints(fills),
      smudges: rects(smudges),
      plates: prints(plates),
      covers: rects(covers),
      tapes: rects(tapes),
      words: [
        for (final line in words)
          if (isIn(line.$2.dx)) line,
      ],
    );
  }

  /// The page with its top left corner at that of the window, [top] of it out
  /// of sight, and [onGround] between its ground and all that stands on it.
  /// Without its ground, what is behind the page shows through.
  Widget build(
    OsmlTokens osml,
    ui.Image cover, {
    double top = 0,
    bool hasGround = true,
    Widget? onGround,
  }) => ClipRect(
    child: Stack(
      fit: StackFit.expand,
      children: [
        if (hasGround) ColoredBox(color: osml.color(.background)),
        ?onGround,
        for (final (rect, color) in plates)
          Positioned.fromRect(
            rect: rect.translate(0, -top),
            child: RawImage(
              image: cover,
              color: osml.color(color),
              fit: BoxFit.fill,
            ),
          ),
        Builder(
          builder: (context) => CustomPaint(
            painter: _SamplePainter(
              this,
              osml,
              MediaQuery.textScalerOf(context),
              top,
            ),
          ),
        ),
        for (final rect in covers)
          Positioned.fromRect(
            rect: rect.translate(0, -top),
            child: RawImage(image: cover, fit: BoxFit.fill),
          ),
        for (final rect in tapes)
          Positioned.fromRect(
            rect: rect.translate(0, -top),
            child: ColoredBox(
              color: osml.color(.secondInkPlate).withValues(alpha: 0.3),
            ),
          ),
      ],
    ),
  );
}

/// The page in a [SampleFrame].
const samplePageKey = ValueKey('page');

/// The frame of the app in a [window] of [compactWindow] or [wideWindow], with
/// [page] and the bar of that size.
class SampleFrame extends StatelessWidget {
  const SampleFrame({
    super.key,
    required this.window,
    required this.page,
    required this.cover,
  });

  final Size window;
  final SamplePage page;
  final ui.Image cover;

  @override
  Widget build(BuildContext context) {
    final osml = context.osml;
    final (heights, bar) = window == compactWindow
        ? (compactBar, barOnCompact)
        : (wideBar, barOnWide);
    return PanelFrame(
      heights: heights,
      page: KeyedSubtree(key: samplePageKey, child: page.build(osml, cover)),
      bar: bar.build(osml, cover, top: window.height - heights.bar),
    );
  }
}

/// Opens a panel from the page of the [SampleFrame].
Future<void> openOverSample(
  WidgetTester tester, {
  required PanelPlace place,
  required WidgetBuilder builder,
}) {
  unawaited(
    showPanel<void>(
      tester.element(find.byKey(samplePageKey)),
      place: place,
      builder: builder,
    ),
  );
  return tester.pumpAndSettle();
}

class _SamplePainter extends CustomPainter {
  const _SamplePainter(this.page, this.osml, this.textScaler, this.top);

  final SamplePage page;
  final OsmlTokens osml;
  final TextScaler textScaler;
  final double top;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.translate(0, -top);
    for (final rect in page.smudges) {
      _paintSmudge(canvas, rect);
    }
    for (final (rect, color) in page.fills) {
      canvas.drawRect(rect, Paint()..color = osml.color(color));
    }
    final line = Paint()
      ..color = osml.color(.border)
      ..style = PaintingStyle.stroke;
    for (final rect in page.frames) {
      canvas.drawRect(rect.deflate(0.5), line);
    }
    for (final (words, at, step, color) in page.words) {
      final text = TextPainter(
        text: TextSpan(
          text: words,
          style: osml.type(step).copyWith(color: osml.color(color)),
        ),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
      )..layout();
      canvas
        ..save()
        ..translate(at.dx, at.dy)
        ..scale(osml.horizontalScale(step), 1);
      text.paint(canvas, Offset.zero);
      canvas.restore();
      text.dispose();
    }
  }

  void _paintSmudge(Canvas canvas, Rect rect) {
    for (final (ink, shift) in const [
      (OsmlColor.secondInkPlate, Offset(3, 6)),
      (OsmlColor.firstInkPlate, Offset.zero),
    ]) {
      canvas.drawOval(
        rect.shift(shift).deflate(8),
        Paint()
          ..color = osml.color(ink).withValues(alpha: 0.6)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
      );
    }
  }

  @override
  bool shouldRepaint(_SamplePainter oldDelegate) =>
      osml != oldDelegate.osml || textScaler != oldDelegate.textScaler;
}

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
  paperHearts(_paintWideRings);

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

const _coverArea = Rect.fromLTWH(0, 0, 100, 100);

/// A pale moon before a yellow band, with a lighter band of sky above it.
void _paintMoon(Canvas canvas) => _drawDiscBeforeBands(
  canvas,
  ground: const Color(0xFF28223C),
  sky: const Color(0xFF40346A),
  band: const Color(0xFFD6BA79),
  disc: const Color(0xFFCDE3C2),
);

/// The same in ice blue before a plum sky.
void _paintSun(Canvas canvas) => _drawDiscBeforeBands(
  canvas,
  ground: const Color(0xFF1D0C18),
  sky: const Color(0xFF5C2450),
  band: const Color(0xFFD8AA5E),
  disc: const Color(0xFFB8DDE3),
);

void _drawDiscBeforeBands(
  Canvas canvas, {
  required Color ground,
  required Color sky,
  required Color band,
  required Color disc,
}) => canvas
  ..drawColor(ground, BlendMode.src)
  ..drawRect(const Rect.fromLTWH(0, 26, 100, 19), Paint()..color = sky)
  ..drawRect(const Rect.fromLTWH(0, 45, 100, 12), Paint()..color = band)
  ..drawCircle(const Offset(50, 38), 22, Paint()..color = disc);

/// A pink disc on green stripes that cross blue ones.
void _paintLattice(Canvas canvas) => _paintDiscOnStripes(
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
void _paintStripes(Canvas canvas) => _paintDiscOnStripes(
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

/// Slanting stripes, each beginning at one of [from] on the top edge.
typedef _Stripes = ({Color ink, double width, List<double> from});

/// A [disc] on stripes that go down to the right, [falling], under others that
/// go down to the left, [rising].
void _paintDiscOnStripes(
  Canvas canvas, {
  required Color ground,
  required _Stripes falling,
  required _Stripes rising,
  required Color disc,
}) {
  canvas.drawColor(ground, BlendMode.src);
  for (final (stripes, slant) in [(falling, 100.0), (rising, -100.0)]) {
    final paint = Paint()
      ..color = stripes.ink
      ..strokeWidth = stripes.width;
    for (final x in stripes.from) {
      canvas.drawLine(Offset(x, 0), Offset(x + slant, 100), paint);
    }
  }
  canvas.drawCircle(const Offset(65, 40), 22, Paint()..color = disc);
}

/// Eight violet rays round a small pink disc.
void _paintRays(Canvas canvas) => _drawRays(
  canvas,
  count: 8,
  ground: const Color(0xFF14201E),
  ray: const Color(0xFF7468CF),
  disc: const Color(0xFFD9B2A8),
);

/// Six pink rays round a small cream disc.
void _paintWideRays(Canvas canvas) => _drawRays(
  canvas,
  count: 6,
  ground: const Color(0xFF20253A),
  ray: const Color(0xFFC463C8),
  disc: const Color(0xFFE9DFC0),
);

void _drawRays(
  Canvas canvas, {
  required int count,
  required Color ground,
  required Color ray,
  required Color disc,
}) {
  const middle = Offset(50, 50);
  final step = math.pi / count;
  canvas.drawColor(ground, BlendMode.src);
  for (var i = 0; i < count; i++) {
    canvas.drawArc(
      Rect.fromCircle(center: middle, radius: 75),
      2 * i * step,
      step,
      true,
      Paint()..color = ray,
    );
  }
  canvas.drawCircle(middle, 10, Paint()..color = disc);
}

/// Green, lilac and brown waves, one below the other.
void _paintWaves(Canvas canvas) {
  canvas.drawColor(const Color(0xFF2C2315), BlendMode.src);
  const inks = [Color(0xFF80632E), Color(0xFF72CF69), Color(0xFFC7AEE0)];
  for (final top in const [-37.0, 20.0, 77.0]) {
    for (final (band, ink) in inks.indexed) {
      final y = top + 14 * band;
      canvas.drawPath(
        Path()
          ..moveTo(0, y)
          ..cubicTo(30, y + 34, 26, y - 26, 44, y - 8)
          ..cubicTo(58, y + 6, 60, y + 20, 100, y + 4),
        Paint()
          ..color = ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 14,
      );
    }
  }
}

/// A mint ring round a red one.
void _paintRings(Canvas canvas) => _paintRingsOn(
  canvas,
  ground: const Color(0xFF2A1C46),
  rings: const [(37, 11, Color(0xFFB4DBC4)), (27, 9, Color(0xFFA0486A))],
);

/// A lilac ring round a turquoise and an olive one, and the last two again in
/// the corners.
void _paintWideRings(Canvas canvas) => _paintRingsOn(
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

/// [rings] of a radius, a width and an ink round one middle.
void _paintRingsOn(
  Canvas canvas, {
  required Color ground,
  required List<(double, double, Color)> rings,
}) {
  canvas.drawColor(ground, BlendMode.src);
  for (final (radius, width, ink) in rings) {
    canvas.drawCircle(
      const Offset(47, 50),
      radius,
      Paint()
        ..color = ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = width,
    );
  }
}

/// A pale ring on violet, and a pale bar from it across yellow stripes.
void _paintSplit(Canvas canvas) {
  const pale = Color(0xFFCADBB8);
  final yellow = Paint()..color = const Color(0xFFCDBB72);
  canvas
    ..drawColor(const Color(0xFF14131A), BlendMode.src)
    ..drawRect(
      const Rect.fromLTWH(0, 0, 47, 100),
      Paint()..color = const Color(0xFF241A40),
    )
    ..drawRect(const Rect.fromLTWH(62.5, 0, 12.5, 100), yellow)
    ..drawRect(const Rect.fromLTWH(87.5, 0, 12.5, 100), yellow)
    ..drawRect(const Rect.fromLTWH(47, 40, 53, 12), Paint()..color = pale)
    ..drawCircle(
      const Offset(25, 50),
      20,
      Paint()
        ..color = pale
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8,
    );
}

const albumOnCompact = SamplePage(
  frames: [
    Rect.fromLTWH(10, 4, 96, 44),
    Rect.fromLTWH(166, 506, 146, 44),
    Rect.fromLTWH(324, 506, 50, 44),
    Rect.fromLTWH(18, 560, 153, 44),
    Rect.fromLTWH(274, 614, 100, 44),
    Rect.fromLTWH(334, 667, 42, 36),
  ],
  fills: [(Rect.fromLTWH(18, 506, 136, 44), .text)],
  smudges: [Rect.fromLTWH(262, 4, 116, 30)],
  covers: [Rect.fromLTWH(11, 51, 368, 368)],
  tapes: [Rect.fromLTWH(152, 50, 62, 12)],
  words: [
    ('<  BACK', Offset(25, 17), .label, .textMuted),
    ('2019 · 11 tracks · 41 min · FLAC …', Offset(20, 422), .body, .textMuted),
    ('(i)', Offset(343, 422), .title, .firstInk),
    ('SALT AND SIGNAL', Offset(18, 447.8), .displaySmall, .text),
    ('Mira Velde', Offset(20, 482), .body, .text),
    ('|>  PLAY', Offset(54, 519), .detail, .textInverse),
    ('>x> SHUFFLE', Offset(189, 519), .detail, .text),
    ('...', Offset(335, 519), .detail, .text),
    ('v_', Offset(30, 573), .label, .firstInk),
    ('DOWNLOAD ALBUM', Offset(54, 573), .label, .text),
    ('4 of 11 on this phone', Offset(185, 573), .detail, .textMuted),
    ('TRACKS  ·  11', Offset(18, 628), .detail, .firstInk),
    ('^v', Offset(197, 627), .label, .firstInk),
    ('SORT', Offset(221, 627), .label, .text),
    ('[ ]', Offset(286, 627), .label, .firstInk),
    ('SELECT', Offset(318, 627), .label, .text),
    ('01', Offset(18, 670), .body, .textMuted),
    ('Salt Line', Offset(50, 670), .body, .text),
    ('3:21', Offset(50, 688), .detail, .textMuted),
    ('...', Offset(342, 676), .title, .text),
  ],
);

/// The top bar of a wide window with Library chosen, and the way back below it.
const _wideTopFrames = [
  Rect.fromLTWH(849, 8, 201, 44),
  Rect.fromLTWH(40, 72, 104, 44),
];
const _wideTopFills = <(Rect, OsmlColor)>[
  (Rect.fromLTWH(40, 16, 24, 30), .text),
  (Rect.fromLTWH(67, 18, 24, 30), .secondInk),
  (Rect.fromLTWH(121, 18, 24, 30), .firstInk),
  (Rect.fromLTWH(240, 18, 84, 28), .text),
  (Rect.fromLTWH(753, 8, 84, 44), .text),
];
const _wideTopWords = <SampleWords>[
  ('O', Offset(46, 11.6), .displaySmall, .textInverse),
  ('S', Offset(73, 13.6), .displaySmall, .textInverse),
  ('M', Offset(100, 11.6), .displaySmall, .text),
  ('L', Offset(127, 13.6), .displaySmall, .textInverse),
  ('Home', Offset(176, 21), .body, .textMuted),
  ('Library', Offset(248, 21), .body, .textInverse),
  ('Search', Offset(348, 21), .body, .textMuted),
  ('Settings', Offset(439, 21), .body, .textMuted),
  ('(!) 3', Offset(773, 21), .detail, .textInverse),
  ('>x> SHUFFLE LIBRARY', Offset(862, 21), .detail, .text),
  ('online 219 tracks', Offset(1084, 22), .body, .textMuted),
  ('<  BACK', Offset(59, 85), .detail, .firstInk),
];

const albumOnWide = SamplePage(
  frames: [
    ..._wideTopFrames,
    Rect.fromLTWH(62, 572, 155, 44),
    Rect.fromLTWH(616, 216, 150, 44),
    Rect.fromLTWH(780, 216, 136, 44),
    Rect.fromLTWH(930, 216, 120, 44),
    Rect.fromLTWH(470, 274, 163, 44),
    Rect.fromLTWH(1110, 274, 106, 44),
    Rect.fromLTWH(958, 430, 81, 30),
    Rect.fromLTWH(1045, 430, 67, 30),
  ],
  fills: [
    ..._wideTopFills,
    (Rect.fromLTWH(470, 216, 132, 44), .text),
    (Rect.fromLTWH(464, 382, 758, 42), .selection),
    (Rect.fromLTWH(464, 426, 758, 41), .panelAlt),
    (Rect.fromLTWH(958, 430, 81, 30), .panel),
    (Rect.fromLTWH(1045, 430, 67, 30), .panel),
  ],
  plates: [
    (Rect.fromLTWH(28.6, 155, 352, 352), .secondInkPlate),
    (Rect.fromLTWH(79, 147.8, 352, 352), .firstInkPlate),
  ],
  covers: [Rect.fromLTWH(53, 129, 350, 350)],
  tapes: [Rect.fromLTWH(184, 128, 64, 14)],
  words: [
    ..._wideTopWords,
    ('2019 · 11 tracks · 41 min', Offset(62, 508), .body, .textMuted),
    ('FLAC · 16 bit · 44.1 kHz', Offset(62, 530), .body, .textMuted),
    ('(i)', Offset(397, 519), .title, .firstInk),
    ('(@)', Offset(74, 585), .label, .firstInk),
    ('GO TO ARTIST', Offset(106, 585), .label, .text),
    ('LIBRARY  ·  ALBUM', Offset(472, 104), .detail, .secondInk),
    ('SALT AND SIGNAL', Offset(470, 118.2), .displayLarge, .text),
    ('Mira Velde', Offset(472, 186), .title, .text),
    ('|>  PLAY', Offset(504, 229), .detail, .textInverse),
    ('>x> SHUFFLE', Offset(641, 229), .detail, .text),
    ('PLAY NEXT', Offset(806, 229), .detail, .text),
    ('+ QUEUE', Offset(957, 229), .detail, .text),
    ('v_', Offset(482, 287), .label, .firstInk),
    ('DOWNLOAD ALBUM', Offset(506, 287), .label, .text),
    ('4 of 11 on this device', Offset(649, 287), .detail, .textMuted),
    ('^v', Offset(1027, 287), .label, .firstInk),
    ('SORT', Offset(1051, 287), .label, .text),
    ('[ ]', Offset(1122, 287), .label, .firstInk),
    ('SELECT', Offset(1154, 287), .label, .text),
    ('01', Offset(498, 350), .body, .textMuted),
    ('Salt Line', Offset(546, 350), .body, .text),
    ('v_ Download', Offset(710, 350), .body, .firstInk),
    ('3:21 [...]', Offset(1120, 350), .body, .text),
    ('02', Offset(498, 394), .body, .firstInk),
    ('Night Drive', Offset(546, 394), .body, .text),
    ('PLAYING', Offset(720, 395), .detail, .firstInk),
    ('4:12 [...]', Offset(1120, 394), .body, .text),
    ('03', Offset(498, 438), .body, .textMuted),
    ('Velvet Notes', Offset(546, 438), .body, .text),
    ('v_ Download', Offset(710, 438), .body, .firstInk),
    ('PLAY NEXT', Offset(967, 438), .label, .text),
    ('+ QUEUE', Offset(1054, 438), .label, .text),
    ('2:43 [...]', Offset(1120, 438), .body, .text),
    ('04', Offset(498, 482), .body, .textMuted),
    ('Soft Moon', Offset(546, 482), .body, .text),
    ('[√] Saved · 192 kbps', Offset(710, 482), .body, .textMuted),
    ('3:36 [...]', Offset(1120, 482), .body, .text),
    ('05', Offset(498, 526), .body, .textMuted),
    ('Hollow Road', Offset(546, 526), .body, .text),
    ('v_ Download', Offset(710, 526), .body, .firstInk),
    ('4:29 [...]', Offset(1120, 526), .body, .text),
    ('06', Offset(498, 570), .body, .textMuted),
    ('Second Sky', Offset(546, 570), .body, .text),
    ('[√] Saved · 192 kbps', Offset(710, 570), .body, .textMuted),
    ('4:51 [...]', Offset(1120, 570), .body, .text),
    ('07', Offset(498, 614), .body, .textMuted),
    ('Amber Garden', Offset(546, 614), .body, .text),
    ('[√] Saved · 192 kbps', Offset(710, 614), .body, .textMuted),
    ('3:25 [...]', Offset(1120, 614), .body, .text),
    ('08', Offset(498, 658), .body, .textMuted),
    ('Distant Tide', Offset(546, 658), .body, .text),
    ('v_ Download', Offset(710, 658), .body, .firstInk),
    ('4:18 [...]', Offset(1120, 658), .body, .text),
  ],
);

/// The album beside the docked queue, which covers all right of 866 and below
/// the top bar.
const albumBesideQueue = SamplePage(
  frames: [
    ..._wideTopFrames,
    Rect.fromLTWH(62, 472, 155, 44),
    Rect.fromLTWH(448, 216, 128, 44),
    Rect.fromLTWH(586, 216, 120, 44),
    Rect.fromLTWH(716, 216, 100, 44),
    Rect.fromLTWH(334, 274, 163, 44),
    Rect.fromLTWH(710, 274, 106, 44),
    Rect.fromLTWH(558, 430, 81, 30),
    Rect.fromLTWH(645, 430, 67, 30),
  ],
  fills: [
    ..._wideTopFills,
    (Rect.fromLTWH(334, 216, 104, 44), .text),
    (Rect.fromLTWH(328, 382, 494, 42), .selection),
    (Rect.fromLTWH(328, 426, 494, 41), .panelAlt),
    (Rect.fromLTWH(558, 430, 81, 30), .panel),
    (Rect.fromLTWH(645, 430, 67, 30), .panel),
  ],
  plates: [
    (Rect.fromLTWH(28.6, 155, 252, 252), .secondInkPlate),
    (Rect.fromLTWH(79, 147.8, 252, 252), .firstInkPlate),
  ],
  covers: [Rect.fromLTWH(53, 129, 250, 250)],
  tapes: [Rect.fromLTWH(137, 128, 64, 14)],
  words: [
    ..._wideTopWords,
    ('2019 · 11 tracks · 41 min', Offset(62, 408), .body, .textMuted),
    ('FLAC · 16 bit · 44.1 kHz', Offset(62, 430), .body, .textMuted),
    ('(i)', Offset(297, 419), .title, .firstInk),
    ('(@)', Offset(74, 485), .label, .firstInk),
    ('GO TO ARTIST', Offset(106, 485), .label, .text),
    ('LIBRARY  ·  ALBUM', Offset(336, 104), .detail, .secondInk),
    ('SALT AND SIGNAL', Offset(334, 118.2), .displayLarge, .text),
    ('Mira Velde', Offset(336, 186), .title, .text),
    ('|>  PLAY', Offset(354, 229), .detail, .textInverse),
    ('>x> SHUFFLE', Offset(462, 229), .detail, .text),
    ('PLAY NEXT', Offset(604, 229), .detail, .text),
    ('+ QUEUE', Offset(733, 229), .detail, .text),
    ('v_', Offset(346, 287), .label, .firstInk),
    ('DOWNLOAD ALBUM', Offset(370, 287), .label, .text),
    ('4 of 11', Offset(513, 287), .detail, .textMuted),
    ('^v', Offset(627, 287), .label, .firstInk),
    ('SORT', Offset(651, 287), .label, .text),
    ('[ ]', Offset(722, 287), .label, .firstInk),
    ('SELECT', Offset(754, 287), .label, .text),
    ('01', Offset(362, 350), .body, .textMuted),
    ('Salt Line', Offset(410, 350), .body, .text),
    ('v_ Download', Offset(574, 350), .body, .firstInk),
    ('3:21 [...]', Offset(720, 350), .body, .text),
    ('02', Offset(362, 394), .body, .firstInk),
    ('Night Drive', Offset(410, 394), .body, .text),
    ('PLAYING', Offset(584, 395), .detail, .firstInk),
    ('4:12 [...]', Offset(720, 394), .body, .text),
    ('03', Offset(362, 438), .body, .textMuted),
    ('Velvet Notes', Offset(410, 438), .body, .text),
    ('PLAY NEXT', Offset(567, 438), .label, .text),
    ('+ QUEUE', Offset(654, 438), .label, .text),
    ('2:43 [...]', Offset(720, 438), .body, .text),
    ('04', Offset(362, 482), .body, .textMuted),
    ('Soft Moon', Offset(410, 482), .body, .text),
    ('[√] Saved', Offset(574, 482), .body, .textMuted),
    ('3:36 [...]', Offset(720, 482), .body, .text),
    ('05', Offset(362, 526), .body, .textMuted),
    ('Hollow Road', Offset(410, 526), .body, .text),
    ('v_ Download', Offset(574, 526), .body, .firstInk),
    ('4:29 [...]', Offset(720, 526), .body, .text),
    ('06', Offset(362, 570), .body, .textMuted),
    ('Second Sky', Offset(410, 570), .body, .text),
    ('[√] Saved', Offset(574, 570), .body, .textMuted),
    ('4:51 [...]', Offset(720, 570), .body, .text),
    ('07', Offset(362, 614), .body, .textMuted),
    ('Amber Garden', Offset(410, 614), .body, .text),
    ('[√] Saved', Offset(574, 614), .body, .textMuted),
    ('3:25 [...]', Offset(720, 614), .body, .text),
    ('08', Offset(362, 658), .body, .textMuted),
    ('Distant Tide', Offset(410, 658), .body, .text),
    ('v_ Download', Offset(574, 658), .body, .firstInk),
    ('4:18 [...]', Offset(720, 658), .body, .text),
  ],
);

/// The header of an artist without its Play and Shuffle.
const artistOnCompact = SamplePage(
  frames: [Rect.fromLTWH(10, 4, 96, 44)],
  words: [
    ('<  BACK', Offset(25, 17), .label, .textMuted),
    ('Mira Velde', Offset(144, 17), .body, .text),
    (
      '5 albums · 7 singles · 56 tracks · 202 min',
      Offset(18, 118),
      .detail,
      .textMuted,
    ),
  ],
);

/// The header of an artist without its picture and its Play and Shuffle.
const artistOnWide = SamplePage(
  frames: _wideTopFrames,
  fills: _wideTopFills,
  words: [
    ..._wideTopWords,
    ('LIBRARY  ·  ARTIST', Offset(292, 104), .detail, .secondInk),
    ('MIRA VELDE', Offset(290, 118.2), .displayLarge, .text),
    (
      '5 albums · 7 singles · 56 tracks · 202 min',
      Offset(292, 188),
      .body,
      .text,
    ),
  ],
);

const albumsOnCompact = SamplePage(
  frames: [
    Rect.fromLTWH(182, 8, 132, 44),
    Rect.fromLTWH(322, 8, 52, 44),
    Rect.fromLTWH(16, 114, 358, 44),
    Rect.fromLTWH(16, 166, 168, 44),
    Rect.fromLTWH(274, 218, 100, 44),
  ],
  fills: [(Rect.fromLTWH(106, 73, 72, 26), .text)],
  words: [
    ('LIBRARY', Offset(18, 15.4), .displayCompact, .text),
    ('>x> SHUFFLE', Offset(198, 21), .detail, .text),
    ('=o=', Offset(331, 21), .detail, .textMuted),
    ('Artists', Offset(24, 76), .body, .textMuted),
    ('Albums', Offset(112.5, 76), .body, .textInverse),
    ('Singles', Offset(191.5, 76), .body, .textMuted),
    ('Tracks', Offset(280, 76), .body, .textMuted),
    (r'o\ Search albums', Offset(34, 127), .body, .textMuted),
    ('Recently added v', Offset(28, 179), .body, .text),
    ('[ ] Downloaded', Offset(202, 179), .body, .textMuted),
    ('23 albums', Offset(18, 231), .detail, .textMuted),
    ('[ ]', Offset(286, 231), .label, .firstInk),
    ('SELECT', Offset(318, 231), .label, .text),
  ],
);

/// The top of the settings, as far down as no sheet of the approved pages lies
/// over it.
const settingsOnCompact = SamplePage(
  frames: [Rect.fromLTWH(10, 4, 96, 44), Rect.fromLTWH(16, 58, 358, 44)],
  fills: [(Rect.fromLTWH(16, 118, 85, 30), .text)],
  words: [
    ('<  BACK', Offset(25, 17), .label, .textMuted),
    ('SETTINGS', Offset(142, 5), .displayCompact, .text),
    (r'o\ Search settings', Offset(34, 71), .body, .textMuted),
    ('Playback', Offset(24, 124), .detail, .textInverse),
    ('Downloads', Offset(113, 124), .detail, .text),
    ('Home', Offset(211, 124), .detail, .text),
    ('Appearance', Offset(266, 124), .detail, .text),
    ('More', Offset(372, 124), .detail, .text),
  ],
);

/// What stands on the mini player and the tabs, whichever tab is chosen: the
/// music that plays, the ground of the tabs and the last two of them.
const _compactBarFills = <(Rect, OsmlColor)>[
  (Rect.fromLTWH(0, 736, 172, 3), .firstInk),
  (Rect.fromLTWH(0, 788, 390, 56), .panel),
];
const _compactBarCovers = [Rect.fromLTWH(14, 739.5, 44, 43.5)];
const _compactBarWords = <SampleWords>[
  ('Night Drive', Offset(66, 742.5), .title, .text),
  ('Mira Velde', Offset(66, 762.5), .detail, .textMuted),
  ('<<-', Offset(254, 754), .body, .text),
  ('||', Offset(299, 752), .title, .text),
  ('->>', Offset(342, 754), .body, .text),
  (r'o\', Offset(234.5, 792), .title, .textMuted),
  ('Search', Offset(220, 810), .detail, .textMuted),
  (':=', Offset(331.5, 792), .title, .text),
  ('Queue 7', Offset(313, 810), .detail, .text),
];

/// The mini player with the tabs, Library chosen, 112 high.
const barOnCompact = SamplePage(
  fills: [..._compactBarFills, (Rect.fromLTWH(106, 790, 88, 40), .text)],
  covers: _compactBarCovers,
  words: [
    ..._compactBarWords,
    (r'/^\', Offset(34.8, 792), .title, .textMuted),
    ('Home', Offset(33, 810), .detail, .textMuted),
    ('[#]', Offset(131.8, 792), .title, .textInverse),
    ('Library', Offset(118, 810), .detail, .textInverse),
  ],
);

/// The mini player with the tabs, Home chosen, 112 high.
const homeBarOnCompact = SamplePage(
  fills: [..._compactBarFills, (Rect.fromLTWH(10, 790, 78, 40), .text)],
  covers: _compactBarCovers,
  words: [
    ..._compactBarWords,
    (r'/^\', Offset(34.8, 792), .title, .textInverse),
    ('Home', Offset(33, 810), .detail, .textInverse),
    ('[#]', Offset(131.8, 792), .title, .textMuted),
    ('Library', Offset(118, 810), .detail, .textMuted),
  ],
);

/// The bottom bar, 62 high.
const barOnWide = SamplePage(
  frames: [Rect.fromLTWH(912, 747, 164, 44), Rect.fromLTWH(1090, 747, 126, 44)],
  fills: [
    (Rect.fromLTWH(0, 738, 1280, 62), .panel),
    (Rect.fromLTWH(336, 767, 270, 2), .border),
    (Rect.fromLTWH(336, 766, 116, 5), .firstInk),
  ],
  covers: [Rect.fromLTWH(40, 747, 44, 44)],
  words: [
    ('Night Drive', Offset(96, 750), .title, .text),
    ('Mira Velde', Offset(96, 770), .body, .textMuted),
    ('1:48', Offset(292, 760), .body, .text),
    ('4:12', Offset(616, 760), .body, .textMuted),
    ('>x>', Offset(680, 761), .body, .firstInk),
    ('<<-', Offset(726, 761), .body, .text),
    ('||', Offset(772, 760), .title, .text),
    ('->>', Offset(818, 761), .body, .text),
    ('<-o', Offset(864, 761), .body, .firstInk),
    ('^ NOW PLAYING', Offset(934, 760), .detail, .text),
    (':= QUEUE 7', Offset(1107, 760), .detail, .text),
  ],
);
