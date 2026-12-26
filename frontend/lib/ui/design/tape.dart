import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'noise.dart';
import 'osml_theme.dart';
import 'rough_cut.dart';
import 'tokens.dart';

// The measures here are from the approved drawing: see tokens.dart.

enum _Held {
  cover,
  loadingCover,
  emptyPlace,
  sheet,
  sheetTop,
  bottomSheet,
  bottomMenu,
}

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

  /// One strip in the middle of the top edge of a cover that loads, 40% as long
  /// as the cover is wide. The first of a row rises to the right by 3 degrees,
  /// and each one after it is turned by 1.5 degrees more, clockwise.
  const Tape.onLoadingCover({
    super.key,
    this.ink = OsmlColor.secondInk,
    this.seed = 0,
    required this.child,
  }) : _held = _Held.loadingCover;

  /// One strip over the middle of the top edge of a place without its cover,
  /// 42% as long as the place is wide and at most 72 pixels.
  const Tape.onEmptyPlace({
    super.key,
    this.ink = OsmlColor.secondInk,
    required this.child,
  }) : seed = 0,
       _held = _Held.emptyPlace;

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

  /// How far a strip on a cover may be from the middle, in parts of the width
  /// of the cover, and by how many degrees it may be turned: half of each to
  /// either side.
  static const _asideOnCover = 0.3;
  static const _turnOnCover = 8.0;

  /// The middle of a strip across a corner, from the sides, and how it is
  /// turned at the left and at the right corner.
  static const _cornerInset = 14.0;
  static const _cornerDrop = 6.0;
  static const _acrossCorners = (-38.0, 36.0);

  @override
  void paint(Canvas canvas, Size size) {
    switch (held) {
      case .cover:
        final aside = (noiseAt(seed, 1, 71) - 0.5) * _asideOnCover * size.width;
        _paintStrip(
          canvas,
          center: Offset(size.width / 2 + aside, -1),
          length: math.min(64, 0.4 * size.width),
          degrees: (noiseAt(seed, 1, 72) - 0.5) * _turnOnCover,
          seed: seed + 1,
        );
      case .loadingCover:
        _paintStrip(
          canvas,
          center: Offset(size.width / 2, -1),
          length: 0.4 * size.width,
          degrees: -3 + 1.5 * seed,
          seed: seed,
        );
      case .emptyPlace:
        _paintStrip(
          canvas,
          center: Offset(size.width / 2, -1),
          length: math.min(72, 0.42 * size.width),
          degrees: -3,
          seed: 1,
        );
      case .sheet:
        _paintPair(
          canvas,
          size,
          inset: _cornerInset,
          length: 70,
          degrees: _acrossCorners,
        );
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
        _paintPair(
          canvas,
          size,
          inset: _cornerInset,
          length: 64,
          degrees: _acrossCorners,
        );
      case .bottomMenu:
        _paintStrip(
          canvas,
          center: const Offset(_cornerInset, _cornerDrop),
          length: 64,
          degrees: _acrossCorners.$1,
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
      center: Offset(inset, _cornerDrop),
      length: length,
      degrees: degrees.$1,
      seed: 3,
    );
    _paintStrip(
      canvas,
      center: Offset(size.width - inset, _cornerDrop),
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
      cutRoughly(strip, seed: seed, amplitude: 0.9),
      Paint()..color = ink.withValues(alpha: 0.26),
    );

    InkMarks(canvas, weight: FontWeight.w400)
      ..strikeLine(
        const MarkLine('::::;:', gap: 6, size: 10),
        strip.centerLeft + const Offset(5, 0),
        strip.centerRight - const Offset(5, 0),
        ink: ink.withValues(alpha: 0.85),
        seed: seed,
      )
      ..dispose();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TapePainter old) =>
      ink != old.ink || seed != old.seed || held != old.held;
}
