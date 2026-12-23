import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'osml_theme.dart';
import 'tokens.dart';

enum _Held { cover, sheet, sheetTop, bottomSheet, bottomMenu }

/// Strips of see-through tape over the edge of [child], which they hold.
///
/// They reach past the child and take no room and no press: it is laid out and
/// pressed as without them.
class Tape extends StatelessWidget {
  /// One strip over the middle of the top edge, 40% as long as the cover is
  /// wide and at most 64 pixels.
  const Tape.onCover({
    super.key,
    this.ink = OsmlColor.secondInk,
    this.seed = 0,
    required this.child,
  }) : _held = _Held.cover;

  /// A strip of 70 pixels across each of the two upper corners.
  const Tape.onSheet({
    super.key,
    this.ink = OsmlColor.secondInk,
    required this.child,
  }) : seed = 0,
       _held = _Held.sheet;

  /// A strip along the top edge at each of the two upper corners, almost level:
  /// 70 pixels long, or 80 on a sheet of 440 pixels and more.
  const Tape.onSheetTop({
    super.key,
    this.ink = OsmlColor.secondInk,
    required this.child,
  }) : seed = 0,
       _held = _Held.sheetTop;

  /// A strip of 64 pixels across each of the two upper corners.
  const Tape.onBottomSheet({
    super.key,
    this.ink = OsmlColor.secondInk,
    required this.child,
  }) : seed = 0,
       _held = _Held.bottomSheet;

  /// A strip of 64 pixels across the upper left corner only.
  const Tape.onBottomMenu({
    super.key,
    this.ink = OsmlColor.secondInk,
    required this.child,
  }) : seed = 0,
       _held = _Held.bottomMenu;

  final OsmlColor ink;

  /// Moves and turns the strip of a cover a little, so that covers in a row
  /// are not taped alike.
  final int seed;

  final Widget child;
  final _Held _held;

  @override
  Widget build(BuildContext context) => CustomPaint(
    foregroundPainter: _TapePainter(
      ink: context.osml.color(ink),
      seed: seed,
      held: _held,
    ),
    child: child,
  );
}

class _TapePainter extends CustomPainter {
  const _TapePainter({
    required this.ink,
    required this.seed,
    required this.held,
  });

  final Color ink;
  final int seed;
  final _Held held;

  @override
  void paint(Canvas canvas, Size size) {
    switch (held) {
      case .cover:
        final aside = (noise(seed, 1, 71) - 0.5) * 0.3 * size.width;
        _paintStrip(
          canvas,
          center: Offset(size.width / 2 + aside, -1),
          length: math.min(64, 0.4 * size.width),
          degrees: noise(seed, 1, 72) * 8 - 4,
          seed: seed + 1,
        );
      case .sheet:
        _paintPair(canvas, size, inset: 14, length: 70, degrees: (-38, 36));
      case .sheetTop:
        final (inset, length) = size.width < 440 ? (34.0, 70.0) : (40.0, 80.0);
        _paintPair(
          canvas,
          size,
          inset: inset,
          length: length,
          degrees: (-6, 5),
        );
      case .bottomSheet:
        _paintPair(canvas, size, inset: 14, length: 64, degrees: (-38, 36));
      case .bottomMenu:
        _paintStrip(
          canvas,
          center: const Offset(14, 6),
          length: 64,
          degrees: -38,
          seed: 3,
        );
    }
  }

  /// Two strips at the top edge, [inset] from the left and the right one.
  void _paintPair(
    Canvas canvas,
    Size size, {
    required double inset,
    required double length,
    required (double, double) degrees,
  }) {
    _paintStrip(
      canvas,
      center: Offset(inset, 6),
      length: length,
      degrees: degrees.$1,
      seed: 3,
    );
    _paintStrip(
      canvas,
      center: Offset(size.width - inset, 6),
      length: length,
      degrees: degrees.$2,
      seed: 4,
    );
  }

  void _paintStrip(
    Canvas canvas, {
    required Offset center,
    required double length,
    required double degrees,
    required int seed,
  }) {
    canvas
      ..save()
      ..translate(center.dx, center.dy)
      ..rotate(degrees * math.pi / 180);
    final strip = Rect.fromCenter(
      center: Offset.zero,
      width: length,
      height: 15,
    );
    canvas.drawPath(
      Path()..addPolygon(_cutRoughly(strip, seed), true),
      Paint()..color = ink.withValues(alpha: 0.26),
    );

    final marks = InkMarks();
    final markInk = ink.withValues(alpha: 0.85);
    final room = length - 10;
    final gaps = (room / 6).round();
    for (var i = 0; i <= gaps; i++) {
      // One mark in six is a semicolon.
      final character = (noise(i, seed, 3) * 6).floor() == 4 ? ';' : ':';
      final x = room * (i / gaps - 0.5);
      marks.strike(
        canvas,
        character,
        Offset(x, 0),
        10,
        markInk,
        weight: FontWeight.w400,
      );
    }
    marks.dispose();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TapePainter old) =>
      ink != old.ink || seed != old.seed || held != old.held;
}

/// The outline of [strip], its edges wandering up to 0.9 pixels off the line.
List<Offset> _cutRoughly(Rect strip, int seed) {
  final corners = [
    strip.topLeft,
    strip.topRight,
    strip.bottomRight,
    strip.bottomLeft,
  ];
  return [
    for (final (side, from) in corners.indexed)
      ..._edge(from, corners[(side + 1) % 4], side, seed),
  ];
}

Iterable<Offset> _edge(Offset from, Offset to, int side, int seed) sync* {
  final along = to - from;
  final across = Offset(-along.dy, along.dx) / along.distance;
  final points = math.max(1, (along.distance / 10).round());
  for (var i = 0; i < points; i++) {
    final off = (noise(i, side, seed) - 0.5) * 2 * 0.9;
    yield from + along * (i / points) + across * off;
  }
}
