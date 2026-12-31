import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'ink_marks.dart';
import 'noise.dart';
import 'rain_clock.dart';
import 'rain_marks.dart';
import 'rain_painter.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// Water that now and then drips from the two ends of the upper edge of a bar
/// and runs down its front. It is laid over the bar, in the same box.
///
/// It draws only on a strip of 36 pixels at each end, only while a drip runs
/// there, and takes no press. Like a `RainLayer` it stops where [TickerMode] is
/// off and while the app is in the background.
class RainDrips extends StatefulWidget {
  const RainDrips({
    super.key,
    required this.isFalling,
    required this.firstInk,
    required this.secondInk,
    required this.background,
  });

  /// Without rain nothing drips.
  final bool isFalling;

  final Color firstInk;
  final Color secondInk;

  /// The colour of the page, which says how much ink a drip needs to be seen.
  final Color background;

  @override
  State<RainDrips> createState() => _RainDripsState();
}

class _RainDripsState extends State<RainDrips> with RainClock {
  final _inkCharacters = InkCharacters();
  final _drips = {
    for (final end in _BarEnd.values)
      end: ValueNotifier(const <_DripCharacter>[]),
  };

  /// Zero until the bar is laid out.
  var _barHeight = 0.0;

  @override
  bool get isFalling => widget.isFalling;

  @override
  void initState() {
    super.initState();
    rainTime.addListener(_takeDrips);
  }

  /// Hands on only what looks new, so that an end is not painted again while
  /// nothing moves there.
  void _takeDrips() {
    for (final MapEntry(key: end, value: shown) in _drips.entries) {
      final drip = end.dripAt(rainTime.value, _barHeight);
      if (!listEquals(drip, shown.value)) shown.value = drip;
    }
  }

  @override
  void dispose() {
    for (final shown in _drips.values) {
      shown.dispose();
    }
    _inkCharacters.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      _barHeight = constraints.maxHeight;
      _takeDrips();
      return Stack(
        children: [
          for (final MapEntry(key: end, value: shown) in _drips.entries)
            Positioned.fromRect(
              rect: end.stripOf(constraints.biggest),
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: widget.isFalling
                      ? _DripPainter(
                          end: end,
                          barWidth: constraints.maxWidth,
                          drip: shown,
                          inkCharacters: _inkCharacters,
                          firstInk: widget.firstInk,
                          secondInk: widget.secondInk,
                          background: widget.background,
                        )
                      : null,
                ),
              ),
            ),
        ],
      );
    },
  );
}

/// A character of a drip, [y] below the top of the bar.
typedef _DripCharacter = ({
  String character,
  double y,
  double size,
  FontWeight weight,
  double strength,
});

enum _BarEnd {
  left(dripsInLoop: 3, isFirstInk: true),
  right(dripsInLoop: 4, isFirstInk: false);

  const _BarEnd({required this.dripsInLoop, required this.isFirstInk});

  static const _stripWidth = 36.0;

  /// How far from the end of the bar the water gathers.
  static const _inset = 12.0;

  final int dripsInLoop;
  final bool isFirstInk;

  Rect stripOf(Size bar) => Rect.fromLTWH(
    this == left ? 0 : bar.width - _stripWidth,
    0,
    _stripWidth,
    bar.height,
  );

  /// Where the drip runs down, from the left side of the bar: the middle of a
  /// column of cells.
  double dripXOn(double barWidth) {
    final x = this == left ? _inset : barWidth - _inset;
    return ((x / rainCell.width).floor() + 0.5) * rainCell.width;
  }

  /// The drip that hangs or runs here at [time], down to the foot of a bar of
  /// [barHeight]; empty between two of them.
  List<_DripCharacter> dripAt(Duration time, double barHeight) {
    final period = rainLoop.inSeconds / dripsInLoop;
    // The two ends begin apart, so that they seldom drip together.
    final first = noiseAt(index, 738, 405);
    final age = (rainSecondsAt(time) / period + first) % 1 * period;
    const swelling = 0.9;
    return age < swelling
        ? _hangingFor(age)
        : _runningFor(age - swelling, barHeight);
  }

  static final double _cornerY = rainCell.height / 2;

  /// The ages, in seconds of the rain, at which the water that hangs grows.
  static const _larger = 0.35;
  static const _largest = 0.65;

  /// How far a drop has run after a second; it is four times as far after two.
  static const _fall = 750.0;

  /// The water swells at the corner, then hangs from it.
  List<_DripCharacter> _hangingFor(double age) => [
    (
      character: age < _larger ? '.' : (age < _largest ? ':' : ';'),
      y: _cornerY,
      size: 13,
      weight: FontWeight.w600,
      strength: 0,
    ),
    if (age >= _largest)
      (
        character: '!',
        y: _cornerY + rainCell.height,
        size: 13,
        weight: FontWeight.w700,
        strength: 0,
      ),
  ];

  /// The drop runs faster and faster until it is past the foot of the bar. The
  /// corner stays wet for half a second.
  List<_DripCharacter> _runningFor(double age, double barHeight) {
    final headY = _cornerY + rainCell.height + _fall * age * age;
    final headRow = (headY / rainCell.height).floor();
    return [
      if (headRow * rainCell.height < barHeight)
        (
          character: '!',
          y: (headRow + 0.5) * rainCell.height,
          size: 13,
          weight: FontWeight(720),
          strength: 1,
        ),
      if (headRow > 1 && (headRow - 1) * rainCell.height < barHeight)
        (
          character: ':',
          y: (headRow - 0.5) * rainCell.height,
          size: 13,
          weight: FontWeight(520),
          strength: 0,
        ),
      if (age < 0.5)
        (
          character: "'",
          y: _cornerY,
          size: 12,
          weight: FontWeight.w500,
          strength: 0,
        ),
    ];
  }
}

class _DripPainter extends RainPainter {
  _DripPainter({
    required this.end,
    required this.barWidth,
    required this.drip,
    required super.inkCharacters,
    required super.firstInk,
    required super.secondInk,
    required super.background,
  }) : super(repaint: drip);

  final _BarEnd end;
  final double barWidth;
  final ValueListenable<List<_DripCharacter>> drip;

  @override
  Iterable<RainMark> marksOn(Size size) {
    final x = end.dripXOn(barWidth) - end.stripOf(Size(barWidth, 0)).left;
    return [
      for (final part in drip.value)
        ...strikeTwice((
          character: part.character,
          center: Offset(x, part.y),
          size: part.size,
          turn: 0,
          weight: part.weight,
          isFirstInk: end.isFirstInk,
          opacity: leastInk.orMore(part.strength, isFirstInk: end.isFirstInk),
        )),
    ];
  }

  @override
  bool shouldRepaint(_DripPainter oldDelegate) =>
      super.shouldRepaint(oldDelegate) || barWidth != oldDelegate.barWidth;
}
