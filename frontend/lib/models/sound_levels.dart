import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/models/sound_bands.dart';

/// How loud each band of [SoundBands] is, from 0 to 1.
final class BandLevels extends ValueEqual {
  /// Throws an [ArgumentError] unless there is a level from 0 to 1 for every
  /// band.
  BandLevels(Iterable<double> levels) : levels = List.unmodifiable(levels) {
    if (this.levels.length != SoundBands.count ||
        !this.levels.every((level) => level >= 0 && level <= 1)) {
      throw ArgumentError.value(levels, 'levels');
    }
  }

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
  const LevelBuffer._(this._stamped);

  /// Levels this far or less behind the last place are kept.
  static const span = Duration(seconds: 5);

  /// In the order of their places, one for each.
  final List<StampedLevels> _stamped;

  /// With [added] at its own place, in whatever order levels arrive.
  LevelBuffer add(StampedLevels added) {
    final all = [
      ..._stamped.where((one) => one.place < added.place),
      added,
      ..._stamped.where((one) => one.place > added.place),
    ];
    final oldest = all.last.place - span;
    return LevelBuffer._([...all.where((one) => one.place >= oldest)]);
  }

  /// The levels at [position], blended between the two places around it. Null
  /// while they are unknown, which is not silence.
  BandLevels? at(Duration? position) {
    if (position == null) return null;
    final next = _stamped.indexWhere((one) => one.place >= position);
    if (next < 0) return null;
    final after = _stamped[next];
    if (after.place == position) return after.levels;
    if (next == 0) return null;
    final before = _stamped[next - 1];
    final part =
        (position - before.place).inMicroseconds /
        (after.place - before.place).inMicroseconds;
    return BandLevels([
      for (final (band, level) in before.levels.levels.indexed)
        level + (after.levels.levels[band] - level) * part,
    ]);
  }

  @override
  List<Object?> get fields => [_stamped];
}
