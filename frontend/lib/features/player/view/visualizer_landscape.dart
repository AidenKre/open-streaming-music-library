import 'dart:math' as math;

import 'package:frontend/models/sound_bands.dart';
import 'package:frontend/models/sound_levels.dart';
import 'package:frontend/ui/design/noise.dart';

/// The time from one line of the landscape to the one behind it.
const landscapeStep = Duration(milliseconds: 125);

/// The pitches named under the landscape, and how far along a line each stands,
/// from 0 to 1.
const landscapePitches = [
  (hz: 60, place: 0.02, name: '60 Hz'),
  (hz: 250, place: 0.27, name: '250'),
  (hz: 1000, place: 0.52, name: '1k'),
  (hz: 4000, place: 0.76, name: '4k'),
  (hz: 16000, place: 0.97, name: '16k'),
];

/// One line of the landscape: a cut through the sound at one moment.
typedef LandscapeCut = ({
  /// How many steps behind the front it stands.
  double age,

  /// Which step of the track it is of, so that its marks travel back with it.
  /// The front line has one of its own and keeps its marks.
  int step,
  bool isFront,

  /// From low to high pitch, from 0 to 1.
  List<double> heights,
});

/// The front line at [position] and up to [lines] behind it, nearest first,
/// each [columns] wide. Where the levels are unknown the ground lies flat.
List<LandscapeCut> landscapeCuts(
  LevelBuffer levels,
  Duration position, {
  required int lines,
  required int columns,
}) {
  final length = landscapeStep.inMicroseconds;
  final front = position.inMicroseconds ~/ length;
  final past = position.inMicroseconds % length / length;
  List<double> heightsAt(Duration moment) =>
      _heights(levels.at(moment), moment, columns);
  return [
    (age: 0, step: _frontStep, isFront: true, heights: heightsAt(position)),
    for (var back = 0; back + past < lines; back++)
      (
        age: back + past,
        step: front - back,
        isFront: false,
        heights: heightsAt(landscapeStep * (front - back)),
      ),
  ];
}

const _frontStep = -1;

/// The part of a line that stays empty at both ends.
const _margin = 0.04;

/// Where on a line, from 0 at its left to 1, the pitch at [place] stands.
double landscapeAlongLine(double place) => _margin + (1 - 2 * _margin) * place;

/// Over this much of a line the ground rises from nothing at its ends.
const _taper = 0.03;

/// The hills over a little rolling ground. High pitches stand a little lower.
List<double> _heights(BandLevels? levels, Duration moment, int columns) {
  final seconds = moment.inMicroseconds / Duration.microsecondsPerSecond;
  return List.generate(columns, (column) {
    final along = ((column + 0.5) / columns - _margin) / (1 - 2 * _margin);
    if (along < 0 || along > 1) return 0;
    final edge = math.min(1.0, math.min(along, 1 - along) / _taper);
    final sound = levels == null ? 0.0 : _levelAt(levels, along);
    final ground = 0.015 + 0.04 * smoothNoiseAt(along * 15, seconds * 2.2, 501);
    return edge * (sound * (1 - 0.12 * along) + ground).clamp(0.0, 1.0);
  }, growable: false);
}

/// Between the two bands round [along].
double _levelAt(BandLevels levels, double along) {
  final above = _bandPlaces.indexWhere((place) => place >= along);
  if (above == 0) return levels.levels.first;
  if (above < 0) return levels.levels.last;
  final part =
      (along - _bandPlaces[above - 1]) /
      (_bandPlaces[above] - _bandPlaces[above - 1]);
  final below = levels.levels[above - 1];
  return below + (levels.levels[above] - below) * part;
}

/// Where the middle of each band stands among the named pitches.
final _bandPlaces = [
  for (var band = 0; band < SoundBands.count; band++)
    math.max(
      _taper,
      _placeOf(
        math.sqrt(SoundBands.edgesHz[band] * SoundBands.edgesHz[band + 1]),
      ),
    ),
];

/// Even in octaves between two named pitches, and on past the outer ones.
double _placeOf(double hz) {
  var next = 1;
  while (next < landscapePitches.length - 1 && landscapePitches[next].hz < hz) {
    next++;
  }
  final low = landscapePitches[next - 1];
  final high = landscapePitches[next];
  final part = math.log(hz / low.hz) / math.log(high.hz / low.hz);
  return low.place + (high.place - low.place) * part;
}
