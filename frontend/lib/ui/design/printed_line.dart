import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'line_look.dart';
import 'osml_theme.dart';

typedef _Inks = ({Color signs, Color secondPrint, Color dashes, Color? handle});

typedef _Setting = ({
  String signs,
  double size,
  bool isPrintedTwice,
  Size handle,
});

/// The line of a progress bar or a slider, through the middle of a box that is
/// 12 pixels high, or 24 with [LineLook.typed], and as wide as the room it is
/// given, or 200 pixels where the room has no end.
class PrintedLine extends StatelessWidget {
  const PrintedLine({
    super.key,
    required this.value,
    required this.look,
    this.handleInk,
    this.isMuted = false,
  });

  /// From 0 to 1; null while it is unknown.
  final double? value;

  final LineLook look;

  /// The colour of the handle at [value]; null for a line without one.
  final Color? handleInk;

  /// Whether the line is in the muted text colour instead of the inks.
  final bool isMuted;

  @override
  Widget build(BuildContext context) {
    final color = context.osml.color;

    return LimitedBox(
      maxWidth: 200,
      child: SizedBox(
        width: double.infinity,
        height: switch (look) {
          .thin => 12,
          .typed => 24,
        },
        child: CustomPaint(
          painter: _LinePainter(
            value: value,
            look: look,
            inks: (
              signs: color(isMuted ? .textMuted : .firstInk),
              secondPrint: color(isMuted ? .textMuted : .secondInk),
              dashes: color(isMuted ? .textMuted : .borderStrong),
              handle: handleInk,
            ),
          ),
        ),
      ),
    );
  }
}

class _LinePainter extends CustomPainter {
  const _LinePainter({
    required this.value,
    required this.look,
    required this.inks,
  });

  final double? value;
  final LineLook look;
  final _Inks inks;

  static const _signGap = 9.0;

  _Setting get _setting => switch (look) {
    .thin => (
      signs: '=',
      size: 13,
      isPrintedTwice: false,
      handle: const Size(7, 20),
    ),
    .typed => (
      signs: '=#==%=',
      size: 15,
      isPrintedTwice: true,
      handle: const Size(9, 28),
    ),
  };

  @override
  void paint(Canvas canvas, Size size) {
    final start = Offset(0, size.height / 2);
    final heavy = InkMarks(canvas, weight: FontWeight.w800);
    if (value case final value?) {
      // On a whole pixel the handle keeps its shape from value to value.
      final reached = (size.width * value).roundToDouble();
      _paintDashes(canvas, start.translate(reached + 10, 0), size.width);
      _paintSigns(heavy, start, reached);
      if (inks.handle case final ink?) {
        _paintHandle(canvas, start.translate(reached, 1), ink);
      }
    } else {
      heavy.strikeRow(
        start,
        size.width,
        gap: _signGap,
        size: _setting.size,
        ink: inks.signs,
        character: (_) => '/',
      );
    }
    heavy.dispose();
  }

  void _paintDashes(Canvas canvas, Offset from, double end) {
    if (from.dx > end) return;
    final light = InkMarks(canvas, weight: FontWeight.w400);
    light.strikeRow(
      from,
      end - from.dx,
      gap: 8,
      size: 11,
      ink: inks.dashes,
      // One dash in twenty is missing.
      character: (place) => noise(place, 3, 7) < 0.05 ? null : '-',
    );
    light.dispose();
  }

  void _paintSigns(InkMarks marks, Offset start, double reached) {
    final length = reached - 8;
    if (length < 0) return;
    final (:signs, :size, :isPrintedTwice, handle: _) = _setting;
    if (isPrintedTwice) {
      marks.strikeRow(
        start.translate(3, 3),
        length,
        gap: _signGap,
        size: size,
        ink: inks.secondPrint.withValues(alpha: 0.75),
        character: (_) => '=',
      );
    }
    marks.strikeRow(
      start,
      length,
      gap: _signGap,
      size: size,
      ink: inks.signs,
      character: (place) => signs[place % signs.length],
    );
  }

  void _paintHandle(Canvas canvas, Offset center, Color ink) {
    final paper = Offset.zero & _setting.handle;
    canvas
      ..save()
      ..translate(center.dx, center.dy)
      ..rotate(5 * math.pi / 180)
      ..drawPath(
        roughlyCut(paper.shift(-paper.center), seed: 4, wander: 0.6),
        Paint()..color = ink,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_LinePainter old) =>
      value != old.value || look != old.look || inks != old.inks;
}
