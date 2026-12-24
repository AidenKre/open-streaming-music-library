import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/sound_bands.dart';

/// How loud each band of [SoundBands] is, from 0 to 1.
final class BandLevels extends ValueEqual {
  /// Throws an [ArgumentError] unless there is a level from 0 to 1 for every
  /// band.
  BandLevels(Iterable<double> levels) : levels = throw UnimplementedError();

  /// From the lowest band to the highest.
  final List<double> levels;

  @override
  List<Object?> get fields => [levels];
}

/// The levels at one place of a sound.
final class StampedLevels extends ValueEqual {
  const StampedLevels({
    required this.soundId,
    required this.place,
    required this.levels,
  });

  /// The `PlayingSound.id` they were computed from.
  final int soundId;

  /// Counted from the start of the track.
  final Duration place;
  final BandLevels levels;

  @override
  List<Object?> get fields => [soundId, place, levels];
}

/// The levels known around the playing position of one sound.
final class LevelBuffer extends ValueEqual {
  const LevelBuffer.empty() : _stamped = const [];

  /// Levels this far or less behind the last place are kept.
  static const span = Duration(seconds: 5);

  /// In the order of their places, one for each.
  final List<StampedLevels> _stamped;

  /// With [added] at its own place, in whatever order levels arrive.
  LevelBuffer add(StampedLevels added) => throw UnimplementedError();

  /// The levels at [position], blended between the two places around it. Null
  /// while they are unknown, which is not silence.
  BandLevels? at(Duration? position) => throw UnimplementedError();

  @override
  List<Object?> get fields => [_stamped];
}
