import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/view/visualizer_landscape.dart';
import 'package:frontend/models/sound_bands.dart';
import 'package:frontend/models/sound_levels.dart';

/// The shape of the landscape that the levels around a position give.
void main() {
  _historyTests();
  _pitchTests();
}

const _lines = 16;
const _columns = 200;
const _now = Duration(seconds: 108);

/// All bands at [level], or only the band [only].
BandLevels _bands(double level, {int? only}) => BandLevels([
  for (var band = 0; band < SoundBands.count; band++)
    only == null || only == band ? level : 0,
]);

LevelBuffer _levelsAt(Duration place, BandLevels levels) =>
    const LevelBuffer.empty().add(
      StampedLevels(soundId: 1, place: place, levels: levels),
    );

List<LandscapeCut> _cuts(LevelBuffer levels, [Duration position = _now]) =>
    landscapeCuts(levels, position, lines: _lines, columns: _columns);

double _top(LandscapeCut cut) => cut.heights.reduce(max);

/// What of a line is only the rolling ground.
const _ground = 0.06;

void _historyTests() {
  group('lines back in time', () {
    test('without levels every line lies flat', () {
      final cuts = _cuts(const LevelBuffer.empty());

      expect(cuts, hasLength(_lines + 1));
      for (final cut in cuts) {
        expect(cut.heights, everyElement(lessThan(_ground)));
      }
    });

    test('each line is the sound a step earlier than the one in front', () {
      final cuts = _cuts(
        _levelsAt(_now - const Duration(seconds: 1), _bands(1)),
      );

      // One second is eight steps: the line eight behind the first of them.
      expect(
        [
          for (final (place, cut) in cuts.indexed)
            if (_top(cut) > _ground) place,
        ],
        [9],
      );
      expect(cuts[9].age, 8);
      expect(cuts.first.isFront, isTrue);
    });

    test('the levels that come first raise the front line alone', () {
      final cuts = _cuts(_levelsAt(_now, _bands(1)));

      expect(_top(cuts.first), greaterThan(0.5));
      expect(cuts.skip(2).map(_top), everyElement(lessThan(_ground)));
    });

    test('between two steps the lines behind the front have moved on', () {
      final half = _now + const Duration(microseconds: 62500);
      final cuts = _cuts(const LevelBuffer.empty(), half);

      expect([for (final cut in cuts.take(3)) cut.age], [0, 0.5, 1.5]);
      expect(cuts[1].step, _cuts(const LevelBuffer.empty()).elementAt(1).step);
      expect(cuts.every((cut) => cut.age < _lines), isTrue);
    });

    test('the front line is of the same step at every position', () {
      int stepAt(Duration position) =>
          _cuts(const LevelBuffer.empty(), position).first.step;

      expect(stepAt(_now + landscapeStep), stepAt(_now));
    });

    test('a louder sound stands higher', () {
      double heightAt(double level) =>
          _top(_cuts(_levelsAt(_now, _bands(level))).first);

      expect(heightAt(1), greaterThan(heightAt(0.5) + 0.3));
    });
  });
}

/// Where along the line, from 0 to 1, the band [band] alone stands highest.
double _peakOfBand(int band) {
  final heights = _cuts(_levelsAt(_now, _bands(1, only: band))).first.heights;
  return (heights.indexOf(heights.reduce(max)) + 0.5) / _columns;
}

void _pitchTests() {
  group('pitches', () {
    test('the bands stand from low at the left to high at the right, '
        'each at its place among the labels', () {
      final peaks = [
        for (var band = 0; band < SoundBands.count; band++) _peakOfBand(band),
      ];

      expect(peaks, orderedEquals([...peaks]..sort()));
      expect(peaks.toSet(), hasLength(SoundBands.count));
      expect(peaks.first, lessThan(0.1));
      expect(peaks.last, greaterThan(0.85));
      // 378 to 550 Hz stands between '250' and '1k', which are at these places.
      expect(peaks[6], inExclusiveRange(0.29, 0.52));
      // 3578 to 5203 Hz stands at '4k'.
      expect(peaks[12], closeTo(0.74, 0.04));
    });
  });
}
