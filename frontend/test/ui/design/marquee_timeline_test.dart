import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/marquee.dart';

Duration _ms(int milliseconds) => Duration(milliseconds: milliseconds);

void main() {
  _lineTests();
  _sharedTests();
  _smoothTests();
}

void _lineTests() {
  test('a line rests 3 s, eases in and out over half a second and comes round '
      'after a gap of 56 px', () {
    // 164 px and the gap are 220 px: 10 s at 22 px/s, and the easing.
    expect(marqueeCycle(textWidth: 164), _ms(13500));
    for (final (milliseconds, shift) in [
      (0, 0.0),
      (2999, 0.0),
      (3250, 0.9993),
      (3500, 5.5),
      (4500, 27.5),
      (13000, 214.5),
      (13250, 219.0007),
      (14500, 0.0),
      (17000, 5.5),
    ]) {
      expect(
        marqueeShift(_ms(milliseconds), textWidth: 164),
        closeTo(shift, 0.001),
        reason: 'after $milliseconds ms',
      );
    }
  });

  test('the speed and the gap grow with the pace, the rest and the easing do '
      'not', () {
    // 328 px and a gap of 112 px at 44 px/s.
    expect(marqueeCycle(textWidth: 328, pace: 2), _ms(13500));
    for (final (milliseconds, shift) in [
      (2999, 0.0),
      (3250, 1.9986),
      (3500, 11.0),
      (4500, 55.0),
      (13000, 429.0),
    ]) {
      expect(
        marqueeShift(_ms(milliseconds), textWidth: 328, pace: 2),
        closeTo(shift, 0.001),
        reason: 'after $milliseconds ms',
      );
    }
  });
}

void _sharedTests() {
  test('a shorter line waits where it came round until the longer one has', () {
    // 54 px and the gap are 110 px: round after 8.5 s of 13.5 s.
    for (final (milliseconds, shift) in [
      (4500, 27.5),
      (8000, 104.5),
      (8600, 110.0),
      (13400, 110.0),
      (13600, 0.0),
      (16400, 0.0),
      (18000, 27.5),
    ]) {
      expect(
        marqueeShift(
          _ms(milliseconds),
          textWidth: 54,
          cycle: const Duration(milliseconds: 13500),
        ),
        closeTo(shift, 0.001),
        reason: 'after $milliseconds ms',
      );
    }
  });
}

void _smoothTests() {
  test('a line never jumps, never turns back and is never faster than its '
      'speed', () {
    const step = 10;
    const round = 197.3 + 56;
    var before = 0.0;
    var rounds = 0;

    for (var at = step; at <= 60000; at += step) {
      final shift = marqueeShift(_ms(at), textWidth: 197.3);
      var moved = shift - before;
      if (moved < 0) {
        moved += round;
        rounds++;
      }
      expect(moved, inInclusiveRange(-1e-6, 0.22 + 1e-6), reason: '$at ms');
      before = shift;
    }

    // One round takes 3 s, 0.5 s and 253.3 px at 22 px/s: 15.01 s.
    expect(rounds, 3);
  });
}
