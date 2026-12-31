import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'line_look.dart';
import 'osml_theme.dart';
import 'rough_cut.dart';

// The measures here are from the approved drawing: see tokens.dart.

typedef _Inks = ({Color signs, Color secondPrint, Color dashes, Color? handle});

typedef _Setting = ({
  String signs,
  double size,
  double gap,

  /// How far before the value the last sign stands.
  double shortOfValue,
  MarkLine dashes,

  /// How far after the value the dashes begin.
  double dashesFrom,

  /// Whether the dashes begin at the start of a line that has no signs.
  bool fillsEmptyLine,
  FontWeight dashesWeight,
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
          .fine || .thin => 12,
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

  _Setting get _setting => switch (look) {
    .fine => (
      signs: '=',
      size: 10,
      gap: 6,
      shortOfValue: 0,
      dashes: const MarkLine('-', gap: 6, size: 10),
      dashesFrom: 6,
      fillsEmptyLine: true,
      dashesWeight: FontWeight.w500,
      isPrintedTwice: false,
      handle: const Size(7, 20),
    ),
    .thin => (
      signs: '=',
      size: 13,
      gap: 9,
      shortOfValue: 8,
      dashes: _looseDashes,
      dashesFrom: 10,
      fillsEmptyLine: false,
      dashesWeight: FontWeight.w400,
      isPrintedTwice: false,
      handle: const Size(7, 20),
    ),
    .typed => (
      signs: '=#==%=',
      size: 15,
      gap: 9,
      shortOfValue: 8,
      dashes: _looseDashes,
      dashesFrom: 10,
      fillsEmptyLine: false,
      dashesWeight: FontWeight.w400,
      isPrintedTwice: true,
      handle: const Size(9, 28),
    ),
  };

  static const _looseDashes = MarkLine('-', gap: 8, size: 11, missing: 0.05);

  /// The least length of a line of signs.
  static const _leastSigns = 8.0;

  /// How far below the line the middle of the handle is, and by how many
  /// degrees it is turned.
  static const _handleDrop = 1.0;
  static const _handleTurn = 5.0;

  @override
  void paint(Canvas canvas, Size size) {
    final start = Offset(0, size.height / 2);
    final heavy = InkMarks.kept(canvas, weight: FontWeight.w800);
    if (value case final value?) {
      // On a whole pixel the handle keeps its shape from value to value.
      final reached = (size.width * value).roundToDouble();
      final hasSigns = reached >= _leastSigns;
      final dashesFrom = hasSigns || !_setting.fillsEmptyLine
          ? reached + _setting.dashesFrom
          : 0.0;
      _paintDashes(canvas, start.translate(dashesFrom, 0), size.width);
      if (hasSigns) _paintSigns(heavy, start, reached);
      if (inks.handle case final ink?) {
        _paintHandle(canvas, start.translate(reached, _handleDrop), ink);
      }
    } else {
      heavy.strikeLine(
        MarkLine('/', gap: _setting.gap, size: _setting.size),
        start,
        size.centerRight(Offset.zero),
        ink: inks.signs,
        seed: 0,
      );
    }
    heavy.dispose();
  }

  void _paintDashes(Canvas canvas, Offset from, double end) {
    if (from.dx > end) return;
    InkMarks.kept(canvas, weight: _setting.dashesWeight)
      ..strikeLine(
        _setting.dashes,
        from,
        Offset(end, from.dy),
        ink: inks.dashes,
        seed: 3,
      )
      ..dispose();
  }

  void _paintSigns(InkMarks marks, Offset start, double reached) {
    final _Setting(:signs, :size, :gap, :shortOfValue, :isPrintedTwice) =
        _setting;
    final end = start.translate(reached - shortOfValue, 0);
    if (isPrintedTwice) {
      const secondPrint = Offset(3, 3);
      marks.strikeLine(
        MarkLine('=', gap: gap, size: size),
        start + secondPrint,
        end + secondPrint,
        ink: inks.secondPrint.withValues(alpha: 0.75),
        seed: 0,
      );
    }
    marks.strikeLine(
      MarkLine(signs, gap: gap, size: size, inTurn: true),
      start,
      end,
      ink: inks.signs,
      seed: 0,
    );
  }

  void _paintHandle(Canvas canvas, Offset center, Color ink) {
    final paper = Offset.zero & _setting.handle;
    canvas
      ..save()
      ..translate(center.dx, center.dy)
      ..rotate(_handleTurn * math.pi / 180)
      ..drawPath(
        cutRoughly(paper.shift(-paper.center), seed: 4, amplitude: 0.6),
        Paint()..color = ink,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_LinePainter old) =>
      value != old.value || look != old.look || inks != old.inks;
}
