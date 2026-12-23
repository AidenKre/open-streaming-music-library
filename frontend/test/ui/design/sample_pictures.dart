import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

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
