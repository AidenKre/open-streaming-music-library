import 'dart:math' as math;
import 'dart:ui';

import 'noise.dart';
import 'rain_clock.dart';
import 'rain_marks.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// Where the rain stands on a page after it has fallen for a time. A page of
/// the same size always has the same rain, and after 20 seconds it begins
/// again without a seam.
///
/// Every character is struck twice, in one ink and, a little off and paler, in
/// the other. The marks are in the order they are struck in.
class Rainfall {
  Rainfall(this.page, {required this.leastInk, this.edge});

  final Size page;

  final LeastInk leastInk;

  /// How far below the top of the page the rain lands, over the whole width.
  /// Without one it falls out at the foot of the page.
  final double? edge;

  late final List<_Drop> _drops = _dropsOf(page, edge);

  /// The marks of each drop in sight. A drop falls down and to the left, and
  /// its characters lean with it. They have at most 20% of their ink, so that a
  /// text stays readable over them.
  List<List<RainMark>> dropsAt(Duration time) {
    final now = rainSecondsAt(time);
    return [
      for (final drop in _drops)
        if (_streakOf(drop, now) case final streak when streak.isNotEmpty)
          streak,
    ];
  }

  /// The splashes on the [edge] and the line of water along it, at full ink;
  /// none without an edge.
  List<RainMark> waterAt(Duration time) {
    final edge = this.edge;
    if (edge == null) return const [];
    final now = rainSecondsAt(time);
    final landings = [
      for (final drop in _drops)
        if (drop.landingX case final x?)
          if (drop.ageAt(now) - drop.fallSeconds case final age
              when age >= 0 && age < _dryingSeconds)
            (drop: drop, x: x, age: age),
    ];
    final middle = edge - rainCell.height / 2;
    return [
      // Raised so far that its other print, struck lower, ends on the edge.
      ..._lineOfWater(landings, now, middle - 2),
      for (final landing in landings)
        if (landing.age < _splashSeconds)
          ..._splashOf(landing, middle, leastInk),
    ];
  }

  List<RainMark> _streakOf(_Drop drop, double now) {
    final age = drop.ageAt(now);
    if (age >= drop.fallSeconds) return const [];
    final headRow = ((drop.fromY + drop.speed * age) / rainCell.height).floor();
    final lowest = math.min(
      drop.toY - rainCell.height / 2,
      page.height + rainCell.height,
    );
    return [
      for (var i = 0; i < drop.length; i++)
        if ((headRow - i + 0.5) * rainCell.height case final y
            when y >= -rainCell.height && y <= lowest)
          ..._characterOf(drop, i, y),
    ];
  }

  /// The character [i] of [drop], counted from its head, at the height [y].
  List<RainMark> _characterOf(_Drop drop, int i, double y) {
    final up = i / (drop.length - 1);
    final weight = drop.isNear ? 840 - 280 * up : 600 - 120 * up;
    final strength = drop.isNear && i == 0 ? 1.0 : 0.0;
    return strikeTwice((
      character: (drop.isNear ? '!|:.' : '|:')[i],
      center: Offset(drop.xAt(y), y),
      size: drop.isNear ? 16 + 2 * drop.nearness : 13,
      turn: _lean,
      weight: FontWeight(weight.round()),
      isFirstInk: drop.isFirstInk,
      opacity: 0.2 * leastInk.orMore(strength, isFirstInk: drop.isFirstInk),
    ));
  }

  /// What has landed spreads along the edge, runs towards the nearer side of
  /// the page and dries up.
  Iterable<RainMark> _lineOfWater(
    List<_Landing> landings,
    double now,
    double y,
  ) sync* {
    final columns = (page.width / rainCell.width).floor();
    for (var column = 0; column < columns; column++) {
      final x = (column + 0.5) * rainCell.width;
      var depth = 0.0;
      for (final landing in landings) {
        depth += _depthAt(x, landing);
      }
      if (depth < 0.1) continue;
      // A ripple runs from the middle to both sides, five waves in a loop.
      final fromMiddle = (x - page.width / 2).abs() / (rainCell.width * 7);
      depth *= 1 + 0.22 * math.sin(2 * math.pi * (fromMiddle - now / 2));

      final level = _depths.where((limit) => depth >= limit).length;
      final isFirstInk = noiseAt(column, 3, 404) < 0.6;
      yield* strikeTwice((
        character: '._-~'[level],
        center: Offset(x, y),
        size: 15,
        turn: 0,
        weight: FontWeight(520 + 60 * level),
        isFirstInk: isFirstInk,
        opacity: leastInk.orMore(
          0.6 + 0.4 * math.min(1, depth),
          isFirstInk: isFirstInk,
        ),
      ));
      if (depth < 1.5) continue;
      yield* strikeTwice((
        character: depth < 2 ? '.' : '~',
        center: Offset(x, y - rainCell.height * 0.55),
        size: 13,
        turn: 0,
        weight: const FontWeight(520),
        isFirstInk: isFirstInk,
        opacity: leastInk.orMore(0, isFirstInk: isFirstInk),
      ));
    }
  }

  /// How deep the water of [landing] is at [x], 1 for a full line.
  ///
  /// While it dries it runs 70 pixels to the side, spreads from 1.3 cells to
  /// 4.8 and gets shallower. That of the nearest drop is the deepest.
  double _depthAt(double x, _Landing landing) {
    final dried = landing.age / _dryingSeconds;
    final toSide = landing.x < page.width / 2 ? -1 : 1;
    final middle = landing.x + toSide * 70 * dried * dried;
    final off = (x - middle) / (rainCell.width * (1.3 + 3.5 * dried));
    return (0.45 + 0.35 * landing.drop.nearness) *
        _smoothStep(0, 0.12, landing.age) *
        (1 - _smoothStep(0.25, 1, dried)) *
        math.exp(-off * off) *
        (1.2 - 0.5 * dried);
  }
}

/// The depths from which the line of water takes its next heavier character.
const _depths = [0.3, 0.65, 1.05];

/// The angle of the fall from the vertical, and of the characters with it.
const _lean = 20 * math.pi / 180;

/// How long the spray of a drop is in the air, in seconds of the rain.
const _splashSeconds = 0.55;

/// How long the water of a drop lies on the edge, in seconds of the rain.
const _dryingSeconds = 3.0;

/// A page narrower than this is mostly covered by its texts and buttons, and
/// gets more rain for its size.
const _narrowWidth = 700.0;

/// How many near drops a pixel of the page has in one loop.
const _dropsPerPixelOnNarrow = 362.7e-6;
const _dropsPerPixel = 186e-6;

/// The parts of the width and of the loop that one drop is after the one
/// before: 1 / 1.3247, the plastic number, and the square of that.
const _footStep = 0.7548776662;
const _startStep = 0.5698402910;

/// A drop that has landed at [x], [age] seconds of the rain ago.
typedef _Landing = ({_Drop drop, double x, double age});

/// One drop of the loop. Times are in seconds of the rain.
class _Drop {
  _Drop({
    required this.index,
    required this.isNear,
    required this.nearness,
    required this.footX,
    required this.start,
    required this.length,
    required this.isFirstInk,
    required double speed,
    required Size page,
    required double? edge,
  }) : _pageHeight = page.height,
       fromY = -rainCell.height * (length + 1),
       toY = edge ?? page.height + rainCell.height * (length + 1) {
    final x = xAt(toY);
    final isOnEdge = edge != null && x >= 4 && x <= page.width - 4;
    landingX = isNear && isOnEdge ? x : null;
    // A slow drop on a high page falls faster, to have landed and dried before
    // the rain begins again.
    final seconds =
        rainLoop.inSeconds - 0.4 - (landingX == null ? 0 : _dryingSeconds);
    this.speed = math.max(speed, (toY - fromY) / seconds);
  }

  final int index;

  /// Far drops are smaller and slower, and leave no water.
  final bool isNear;

  /// From 0 to 1 among the near drops, 0 for a far one.
  final double nearness;

  /// Where it crosses the foot of the page.
  final double footX;

  final double start;

  /// How many characters it has.
  final int length;

  final bool isFirstInk;
  final double _pageHeight;

  /// The heights its head falls from and to.
  final double fromY;
  final double toY;

  /// Where it lands on the edge; null when it leaves no water there.
  late final double? landingX;

  /// In pixels a second of the rain.
  late final double speed;

  double get fallSeconds => (toY - fromY) / speed;

  /// How long ago it began to fall.
  double ageAt(double now) => (now - start) % rainLoop.inSeconds;

  double xAt(double y) => footX + math.tan(_lean) * (_pageHeight - y);
}

List<_Drop> _dropsOf(Size page, double? edge) {
  final perPixel = page.width < _narrowWidth
      ? _dropsPerPixelOnNarrow
      : _dropsPerPixel;
  final near = (page.width * page.height * perPixel).round();
  final far = (near * 0.6).round();
  // Those that cross the foot left of the page have fallen through it before.
  final reach = math.tan(_lean) * page.height;

  // Multiples of the two steps lie evenly over the width and over the loop,
  // however many there are.
  double footX(int i, double first) =>
      (first + i * _footStep) % 1 * (page.width + reach) - reach;
  double start(int i, double first) =>
      (first + i * _startStep) % 1 * rainLoop.inSeconds;

  return [
    for (var i = 0; i < near; i++)
      if (noiseAt(i, 2, 401) case final nearness)
        _Drop(
          index: i,
          isNear: true,
          nearness: nearness,
          footX: footX(i, 0.5),
          start: start(i, 0.5),
          length: nearness > 0.5 ? 4 : 3,
          isFirstInk: noiseAt(i, 5, 401) < 0.6,
          speed: 225 + 225 * nearness,
          page: page,
          edge: edge,
        ),
    for (var i = 0; i < far; i++)
      _Drop(
        index: i,
        isNear: false,
        nearness: 0,
        footX: footX(i, 0.27),
        start: start(i, 0.81),
        length: 2,
        isFirstInk: noiseAt(i, 5, 402) < 0.5,
        speed: 130 + 45 * noiseAt(i, 2, 402),
        page: page,
        edge: edge,
      ),
  ];
}

/// Seven small characters thrown up and to both sides, each fading as it
/// shrinks. [y] is where the drop has met the edge.
///
/// Each starts a little later than the drop lands, by up to a quarter of the
/// time, and flies in an arc: at most 22 pixels up, and 1 to 4.5 cells aside.
/// The force of the drop, from 0.7 for the farthest to 1.3, scales both.
Iterable<RainMark> _splashOf(
  _Landing landing,
  double y,
  LeastInk leastInk,
) sync* {
  const characters = ";:,'`\u00B7.";
  final (:drop, :x, :age) = landing;
  final force = 0.7 + 0.6 * drop.nearness;
  for (var i = 0; i < 7; i++) {
    final delay = 0.25 * noiseAt(drop.index, i, 412);
    final part = (age / _splashSeconds - delay) / (1 - delay);
    if (part < 0) continue;
    final side = (i + drop.index).isEven ? -1 : 1;
    final reach = (0.7 + 2.3 * noiseAt(drop.index, i, 410)) * force * 1.5;
    final out = 0.25 + reach * part * (2 - part);
    final lift = 22 * (0.35 + 0.65 * noiseAt(drop.index, i, 411)) * force;
    final up = lift * 4 * part * (1 - part);
    final faded = part * characters.length + 1.6 * noiseAt(drop.index, i, 413);
    final isFirstInk = drop.isFirstInk != ((i + drop.index) % 3 == 0);
    yield* strikeTwice(
      (
        character: characters[math.min(faded.floor(), characters.length - 1)],
        center: Offset(
          _rounded(x + side * rainCell.width * out, rainCell.width / 2),
          y + rainCell.height * 0.2 - _rounded(up, rainCell.height / 4),
        ),
        size: _rounded(9 - 2 * part, 0.5),
        turn: 0,
        weight: const FontWeight(860),
        isFirstInk: isFirstInk,
        opacity: leastInk.orMore(1 - 0.3 * part, isFirstInk: isFirstInk),
      ),
      outOfRegister: const Offset(1.65, 1.65),
      inkShare: 0.9,
    );
  }
}

/// The multiple of [step] nearest to [value].
double _rounded(double value, double step) => (value / step).round() * step;

/// Rises smoothly from 0 at [from] to 1 at [to].
double _smoothStep(double from, double to, double x) {
  final part = ((x - from) / (to - from)).clamp(0.0, 1.0);
  return part * part * (3 - 2 * part);
}
