import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'motion.dart';
import 'noise.dart';
import 'osml_theme.dart';
import 'typed_character.dart';

/// The characters of a cover place, thin to heavy. Neighbours take the next.
const _screens = [
  '.:;+x%#@',
  '.,coO08@',
  '.-~+==##',
  "'\"//(X%&",
  r':;*?&$@M',
  ".'!|][H#",
  "'`^\"*+%#",
];

/// The weight of each character of a screen.
const _weights = [
  FontWeight(300),
  FontWeight(340),
  FontWeight(380),
  FontWeight(430),
  FontWeight(500),
  FontWeight(580),
  FontWeight(680),
  FontWeight(800),
];

/// How strongly a loading place is printed at [time], from 0.3 to 1: one wave
/// of 2 s that crosses all places with the same [time].
///
/// [seed] is the number of the row or tile; the wave reaches each one 0.44 s
/// after the one before. [along] is the position in it, from 0 to 1.
double shimmerWave(Duration time, {required int seed, double along = 0}) =>
    0.3 + 0.7 * _wave(time, 0.22 * seed + along);

/// A wave from 0 to 1 that takes 2 s to pass, with narrow crests. It comes to
/// a place 1 further [ahead] a whole wave later.
double _wave(Duration time, double ahead) {
  final passed = time.inMicroseconds / (2 * Duration.microsecondsPerSecond);
  final height = 0.5 + 0.5 * sin(2 * pi * (ahead - passed));
  return height * height;
}

/// Lets all loading places below it share one wave, whenever each of them
/// appears. A place without a group above it has a wave of its own, which
/// starts when the place appears.
///
/// A place also stands still where its own [OsmlMotion] or ticker mode says so.
/// While no place moves, the group asks for no frame.
class ShimmerGroup extends StatelessWidget {
  const ShimmerGroup({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => MotionClock(
    builder: (context, time) => _GroupTime(time: time, child: child),
  );
}

class _GroupTime extends InheritedWidget {
  const _GroupTime({required this.time, required super.child});

  final ValueListenable<Duration> time;

  @override
  bool updateShouldNotify(_GroupTime oldWidget) => time != oldWidget.time;
}

/// The place of a cover that loads: a field of typed characters, in the muted
/// text colour, that fills the box it is given. A band of heavier ones crosses
/// it from the upper left to the lower right in 2 s.
///
/// Where [OsmlMotion] does not allow motion it stands as at time zero. A
/// screen reader skips it.
class CoverShimmer extends StatelessWidget {
  const CoverShimmer({super.key, this.seed = 0});

  /// The number of the tile. Neighbours are printed with other characters, and
  /// the band reaches each a little later than the one before.
  final int seed;

  @override
  Widget build(BuildContext context) {
    final color = context.osml.color(.textMuted);
    return _Shimmer(
      painter: (time) => _CoverPainter(time, seed: seed, color: color),
    );
  }
}

/// The two lines under a cover whose names load: dashes over 72% and 46% of
/// the width, 36 px high in all, that fade with [shimmerWave].
///
/// It stands still and is read as [CoverShimmer] is.
class NameShimmer extends StatelessWidget {
  const NameShimmer({super.key, this.seed = 0});

  /// The number of the tile.
  final int seed;

  @override
  Widget build(BuildContext context) {
    final color = context.osml.color(.border);
    return SizedBox(
      height: 36,
      child: _Shimmer(
        painter: (time) => _NamePainter(time, seed: seed, color: color),
      ),
    );
  }
}

/// A list row that loads, as wide as its room and 46 px high: the outline of a
/// cover, two lines of dashes for the names and a short one for the length,
/// that fade with [shimmerWave].
///
/// It stands still and is read as [CoverShimmer] is.
class RowShimmer extends StatelessWidget {
  const RowShimmer({super.key, this.seed = 0});

  /// The number of the row. The names in each are of another length.
  final int seed;

  @override
  Widget build(BuildContext context) {
    final color = context.osml.color(.borderStrong);
    return SizedBox(
      height: 46,
      child: _Shimmer(
        painter: (time) => _RowPainter(time, seed: seed, color: color),
      ),
    );
  }
}

/// Fills its room with a print that changes with the time of its group, or its
/// own.
class _Shimmer extends StatefulWidget {
  const _Shimmer({required this.painter});

  final _ShimmerPainter Function(ValueListenable<Duration> time) painter;

  @override
  State<_Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<_Shimmer> {
  /// The time of the group when the ticker mode here was turned off, null while
  /// it is on.
  Duration? _held;

  @override
  Widget build(BuildContext context) {
    final group = context.dependOnInheritedWidgetOfExactType<_GroupTime>();
    return group == null
        ? MotionClock(builder: (context, time) => _printAt(time))
        : _printAt(_timeIn(group));
  }

  /// The time of [group], or a fixed one where this place stands still: the
  /// clock of a group stops only when nothing listens to it.
  ValueListenable<Duration> _timeIn(_GroupTime group) {
    if (!OsmlMotion.allowedOf(context)) {
      _held = null;
      return const AlwaysStoppedAnimation(Duration.zero);
    }
    if (!TickerMode.valuesOf(context).enabled) {
      return AlwaysStoppedAnimation(_held ??= group.time.value);
    }
    _held = null;
    return group.time;
  }

  Widget _printAt(ValueListenable<Duration> time) => RepaintBoundary(
    child: CustomPaint(size: Size.infinite, painter: widget.painter(time)),
  );
}

abstract class _ShimmerPainter extends CustomPainter {
  const _ShimmerPainter(this.time, {required this.seed, required this.color})
    : super(repaint: time);

  final ValueListenable<Duration> time;
  final int seed;
  final Color color;

  @override
  bool shouldRepaint(_ShimmerPainter oldDelegate) =>
      time != oldDelegate.time ||
      seed != oldDelegate.seed ||
      color != oldDelegate.color;

  /// [color] at [opacity] of the strength the wave has [along] this place.
  Color inkAt(double along, {double opacity = 1}) {
    // As many strengths as can be told apart, for each is laid out and kept.
    const steps = 40;
    final strength = shimmerWave(time.value, seed: seed, along: along);
    final printed = (strength * steps).round() / steps;
    return color.withValues(alpha: color.a * opacity * printed);
  }
}

class _CoverPainter extends _ShimmerPainter {
  const _CoverPainter(super.time, {required super.seed, required super.color});

  static const _cell = Size(6, 9);

  @override
  void paint(Canvas canvas, Size size) {
    final screen = _screens[seed % _screens.length];
    final ink = color.withValues(alpha: color.a * 0.8);
    for (var row = 0; row < size.height ~/ _cell.height; row++) {
      for (var column = 0; column < size.width ~/ _cell.width; column++) {
        final x = (column + 0.5) * _cell.width;
        final y = (row + 0.5) * _cell.height;
        final across = (x / size.width + y / size.height) / 2;
        final grain = 0.5 * (noiseAt(column, row, 7 + seed) - 0.5);
        final tone = 0.6 * _wave(time.value, across + 0.15 * seed) + grain;
        if (tone <= 0.02) continue;
        final step = (tone * screen.length).floor();
        typeCharacter(
          canvas,
          screen[step],
          Offset(x, y),
          size: 10.5,
          weight: _weights[step],
          color: ink,
        );
      }
    }
  }
}

class _NamePainter extends _ShimmerPainter {
  const _NamePainter(super.time, {required super.seed, required super.color});

  @override
  void paint(Canvas canvas, Size size) {
    _dashes(canvas, (0, 0.72 * size.width), 9, inkAt(0.1), heavy: true);
    _dashes(canvas, (0, 0.46 * size.width), 27, inkAt(0.2));
  }
}

class _RowPainter extends _ShimmerPainter {
  const _RowPainter(super.time, {required super.seed, required super.color});

  @override
  void paint(Canvas canvas, Size size) {
    _outline(canvas, const Rect.fromLTWH(2, 5, 36, 36));

    const start = 54.0;
    final room = size.width - 120;
    final first = room * (0.35 + 0.4 * noiseAt(seed, 1, 81));
    final second = room * (0.2 + 0.25 * noiseAt(seed, 2, 81));
    _dashes(
      canvas,
      (start, start + first),
      14,
      inkAt(0.08, opacity: 0.8),
      heavy: true,
    );
    _dashes(canvas, (start, start + second), 32, inkAt(0.14, opacity: 0.55));
    _dashes(
      canvas,
      (size.width - 40, size.width),
      23,
      inkAt(0.5, opacity: 0.55),
    );
  }

  /// A typed box, with some of the characters of its top and foot missing.
  void _outline(Canvas canvas, Rect box) {
    final ink = inkAt(0, opacity: 0.8);
    void type(String character, Offset at) => typeCharacter(
      canvas,
      character,
      at,
      size: character == '+' ? 11 : 10.5,
      weight: character == '+' ? FontWeight.w500 : FontWeight.w400,
      color: ink,
    );

    for (final (side, y) in [box.top, box.bottom].indexed) {
      final noise = 80 + seed + side;
      for (var i = 0; i < 5; i++) {
        if (noiseAt(i, noise, 7) < 0.04 || noiseAt(i, noise, 3) >= 0.5) {
          continue;
        }
        type('-', Offset(box.left + 7 + 5.5 * i, y));
      }
    }
    for (final x in [box.left, box.right]) {
      for (final y in [9.0, 18.0, 27.0]) {
        type(':', Offset(x, box.top + y));
      }
      type('+', Offset(x, box.top));
      type('+', Offset(x, box.bottom));
    }
  }
}

/// Types dashes from one end of [span] to the other at the height [y]; in a
/// [heavy] line every second one is double.
void _dashes(
  Canvas canvas,
  (double, double) span,
  double y,
  Color color, {
  bool heavy = false,
}) {
  final (start, end) = span;
  final gaps = max(1, ((end - start) / 6).round());
  for (var i = 0; i <= gaps; i++) {
    typeCharacter(
      canvas,
      heavy && i.isOdd ? '=' : '-',
      Offset(start + (end - start) * i / gaps, y),
      size: 11,
      weight: heavy ? FontWeight.w700 : FontWeight.w600,
      color: color,
    );
  }
}
