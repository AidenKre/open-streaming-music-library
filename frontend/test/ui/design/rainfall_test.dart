import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/rainfall.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

/// The slant of the fall: a drop stands this much further left for each pixel
/// it has come down.
final double _slant = math.tan(20 * math.pi / 180);

/// Every moment of the rain that the layer draws, ten a second, before the
/// rain begins again.
final _moments = [
  for (var i = 0; i < 200; i++) Duration(milliseconds: 100 * i),
];

void main() {
  _dropPlaceTests();
  _dropCountTests();
  _seamTests();
  _landingTests();
  _inkTests();
}

/// Whether [mark] is the print of [character] in the first ink, or else in the
/// second, that stands at [center] in the type size [size].
bool _isAt(
  RainMark mark,
  String character,
  Offset center, {
  required double size,
  required bool isFirstInk,
}) =>
    mark.character == character &&
    mark.isFirstInk == isFirstInk &&
    (mark.center - center).distance < 0.05 &&
    (mark.size - size).abs() < 0.05;

void _dropPlaceTests() {
  // Characters of the approved drawing, each in the ink that is struck on top:
  // the head and the tail of near drops, and the head of far ones.
  const approved = <(String, Offset, {int at, double size, bool isFirstInk})>[
    (at: 1300, '!', Offset(238.99, 488), size: 16.92, isFirstInk: true),
    (at: 1300, ':', Offset(250.64, 456), size: 16.92, isFirstInk: true),
    (at: 1300, '!', Offset(289.52, 216), size: 17.05, isFirstInk: false),
    (at: 1300, '.', Offset(306.99, 168), size: 17.05, isFirstInk: false),
    (at: 1300, '|', Offset(259.25, 216), size: 13, isFirstInk: true),
    (at: 2600, '!', Offset(163.29, 696), size: 16.92, isFirstInk: true),
    (at: 2600, '!', Offset(213.81, 424), size: 17.05, isFirstInk: false),
    (at: 2600, '|', Offset(224.31, 312), size: 13, isFirstInk: true),
  ];

  test('the drops of a phone page stand where the approved drawing has them '
      'after 1.3 and 2.6 seconds, and lean with their fall', () {
    final rain = Rainfall(_phone, edge: 732);

    for (final (character, center, :at, :size, :isFirstInk) in approved) {
      final found = [
        for (final drop in rain.dropsAt(Duration(milliseconds: at)))
          for (final mark in drop)
            if (_isAt(
              mark,
              character,
              center,
              size: size,
              isFirstInk: isFirstInk,
            ))
              mark,
      ];
      expect(found, hasLength(1), reason: '$character at $center, $at ms');
      expect(found.single.turn, closeTo(20 * math.pi / 180, 0.001));
    }
  });
}

void _dropCountTests() {
  // The most drops the approved drawing has in sight at once.
  for (final (name, page, edge, most) in [
    ('phone page with a bar', _phone, 732.0, 77),
    ('phone page without a bar', _phone, null, 83),
    ('wide page with a bar', _desktop, 738.0, 111),
    ('wide page without a bar', _desktop, null, 126),
  ]) {
    test('a $name never has more than $most drops in sight', () {
      final rain = Rainfall(page, edge: edge);

      final counts = [
        for (final moment in _moments) rain.dropsAt(moment).length,
      ];

      expect(counts.reduce(math.max), inInclusiveRange(1, most));
    });
  }
}

/// How far down each of [drops] has come, by the line it falls along. The
/// first print of a drop is left of its second one, so the leftmost line is
/// that of the drop.
Map<int, double> _depths(List<List<RainMark>> drops) => {
  for (final drop in drops)
    (drop
                .map((mark) => mark.center.dx + _slant * mark.center.dy)
                .reduce(math.min) *
            1000)
        .round(): drop
        .map((mark) => mark.center.dy)
        .reduce(math.max),
};

void _seamTests() {
  test('on a tall page every drop falls on to the foot, also when the rain '
      'begins again', () {
    const height = 1600.0;
    final rain = Rainfall(const Size(800, height));

    var now = _depths(rain.dropsAt(Duration.zero));
    expect(now, isNotEmpty);
    for (final moment in [..._moments.skip(1), const Duration(seconds: 20)]) {
      final next = _depths(rain.dropsAt(moment));
      for (final MapEntry(key: line, value: depth) in now.entries) {
        // In a tenth of a second a drop falls less than 60 pixels.
        if (depth > height - 60) continue;
        expect(
          next[line],
          inInclusiveRange(depth, depth + 60),
          reason: 'the drop at $depth, just before $moment',
        );
      }
      now = next;
    }
    expect(now, _depths(rain.dropsAt(Duration.zero)));
  });
}

void _landingTests() {
  // On this page one drop lands 5.3 seconds after the start, 73 pixels from the
  // left. The one before has dried by then, and the next lands at 11.2 seconds.
  const page = Size(100, 120);
  const falling = Duration(milliseconds: 5200);
  const landed = Duration(milliseconds: 5600);
  const splashGone = Duration(milliseconds: 6600);
  const dry = Duration(milliseconds: 11000);

  bool isSpray(RainMark mark) => mark.size < 10;

  test('a drop ends on the edge in a splash and a line of water around it, '
      'which dry up one after the other', () {
    final rain = Rainfall(page, edge: 100);

    expect(rain.dropsAt(falling), hasLength(1));
    expect(rain.waterAt(falling), isEmpty);

    expect(rain.dropsAt(landed), isEmpty);
    final spray = rain.waterAt(landed).where(isSpray);
    expect(spray.any((mark) => mark.center.dx < 73), isTrue);
    expect(spray.any((mark) => mark.center.dx > 73), isTrue);
    expect(spray.any((mark) => mark.center.dy < 90), isTrue);
    final line = rain.waterAt(landed).where((mark) => !isSpray(mark));
    for (final x in [67.5, 76.5, 85.5]) {
      expect(
        line.any((mark) => (mark.center - Offset(x, 92)).distance < 0.05),
        isTrue,
        reason: 'the line of water at $x',
      );
    }
    expect(line.every((mark) => mark.center.dx > 50), isTrue);

    expect(rain.waterAt(splashGone), isNotEmpty);
    expect(rain.waterAt(splashGone).where(isSpray), isEmpty);
    expect(rain.waterAt(dry), isEmpty);
  });

  test('without an edge a drop falls out at the foot and leaves no water', () {
    final rain = Rainfall(page);

    final [drop] = rain.dropsAt(const Duration(milliseconds: 5400));

    expect(
      drop.map((mark) => mark.center.dy).reduce(math.max),
      greaterThan(100),
    );
    for (final moment in _moments) {
      expect(rain.waterAt(moment), isEmpty);
    }
  });
}

void _inkTests() {
  test('a falling drop has at most a fifth of its ink, down to the edge, and '
      'the water has far more and stays just above the edge', () {
    const edge = 732.0;
    final rain = Rainfall(_phone, edge: edge);
    final drops = [
      for (final moment in _moments)
        for (final drop in rain.dropsAt(moment)) ...drop,
    ];
    final water = [for (final moment in _moments) ...rain.waterAt(moment)];

    final densest = drops.map((mark) => mark.opacity).reduce(math.max);
    expect(densest, closeTo(0.2, 0.001));
    for (final mark in water) {
      expect(mark.opacity, greaterThan(0.25));
      expect(mark.center.dy, inInclusiveRange(edge - 40, edge));
    }
    expect(water.map((mark) => mark.opacity).reduce(math.max), closeTo(1, 0.1));
  });
}
