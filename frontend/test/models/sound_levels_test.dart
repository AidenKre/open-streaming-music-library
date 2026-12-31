import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/sound_levels.dart';

Duration _ms(int milliseconds) => Duration(milliseconds: milliseconds);

/// Silence but for the [lowest] and the [highest] band.
BandLevels _levels(double lowest, double highest) =>
    BandLevels([lowest, ...List.filled(14, 0), highest]);

StampedLevels _at(int milliseconds, double lowest, [double highest = 0]) =>
    StampedLevels(
      soundId: 1,
      place: _ms(milliseconds),
      levels: _levels(lowest, highest),
    );

LevelBuffer _bufferOf(Iterable<StampedLevels> stamped) =>
    stamped.fold(const LevelBuffer.empty(), (buffer, one) => buffer.add(one));

Matcher _isAbout(double lowest, double highest) => isA<BandLevels>()
    .having((l) => l.levels.first, 'lowest', closeTo(lowest, 1e-9))
    .having((l) => l.levels.last, 'highest', closeTo(highest, 1e-9));

void _bandLevels() {
  test('there is one level from 0 to 1 for each of 16 bands', () {
    expect(_levels(0, 1).levels, hasLength(16));
    for (final wrong in [
      List.filled(15, 0.5),
      List.filled(17, 0.5),
      [...List.filled(15, 0.5), 1.01],
      [-0.01, ...List.filled(15, 0.5)],
      [double.nan, ...List.filled(15, 0.5)],
    ]) {
      expect(() => BandLevels(wrong), throwsArgumentError);
    }
  });

  test('a list changed after it was handed over changes nothing', () {
    final handed = List.filled(16, 0.5);
    final levels = BandLevels(handed);
    handed[0] = 1;
    expect(levels.levels.first, 0.5);
  });
}

void _blending() {
  test('between two places the levels are blended by the distance', () {
    final buffer = _bufferOf([_at(1000, 0.2, 1), _at(1400, 0.6)]);
    expect(buffer.at(_ms(1000)), _isAbout(0.2, 1));
    expect(buffer.at(_ms(1100)), _isAbout(0.3, 0.75));
    expect(buffer.at(_ms(1400)), _isAbout(0.6, 0));
  });

  test('outside the places and at no position the levels are unknown', () {
    final buffer = _bufferOf([_at(1000, 0.2), _at(1400, 0.6)]);
    expect(buffer.at(_ms(999)), isNull);
    expect(buffer.at(_ms(1401)), isNull);
    expect(buffer.at(null), isNull);
    expect(const LevelBuffer.empty().at(_ms(0)), isNull);
  });
}

void _adding() {
  test('levels sent twice for a place are the later ones', () {
    final buffer = _bufferOf([_at(0, 0.1), _at(100, 0.2), _at(0, 0.9)]);
    expect(buffer.at(_ms(0)), _isAbout(0.9, 0));
  });

  test('levels are kept up to 5 seconds behind the last place', () {
    final buffer = _bufferOf([_at(0, 0.1), _at(1, 0.2), _at(5001, 0.7)]);
    expect(buffer.at(_ms(0)), isNull);
    expect(buffer.at(_ms(1)), _isAbout(0.2, 0));
    expect(buffer.add(_at(0, 0.1)), buffer, reason: 'come too late');
  });

  test('levels are at their own places in whatever order they come', () {
    final random = Random(7);
    // The level of the lowest band rises with the place, so blending gives the
    // position itself.
    final inOrder = [for (var i = 0; i <= 40; i++) _at(i * 100, i / 40)];
    for (var round = 0; round < 20; round++) {
      final buffer = _bufferOf([...inOrder]..shuffle(random));
      for (var i = 0; i < 20; i++) {
        final position = random.nextInt(4001);
        expect(buffer.at(_ms(position)), _isAbout(position / 4000, 0));
      }
      expect(buffer.at(_ms(4001)), isNull);
    }
  });
}

void main() {
  group('the levels of the bands', _bandLevels);
  group('the levels at a position', _blending);
  group('adding levels', _adding);
}
