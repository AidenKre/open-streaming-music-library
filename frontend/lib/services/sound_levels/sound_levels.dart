import 'package:frontend/models/sound_levels.dart';
import 'package:frontend/playback/playing_sound.dart';
import 'package:riverpod/riverpod.dart';

/// The source failed with [error] at the sound [soundId].
final class SoundLevelsFailure implements Exception {
  const SoundLevelsFailure(this.soundId, this.error);

  final int soundId;
  final Object error;
}

/// Computes the levels of the sound that plays, on this device.
///
/// Playback never waits for it. It computes and fetches nothing before
/// [follow], after [stop] and while the sound is paused.
abstract interface class SoundLevels {
  /// Can be listened to again after a subscription ended. Levels are sent
  /// before the sound reaches their place, less than [LevelBuffer.span] ahead,
  /// and none while the source has none. Every error is a
  /// [SoundLevelsFailure]; it can arrive once another sound is followed.
  Stream<StampedLevels> get levels;

  /// Starts to compute the levels of [sound] from [position], in place of the
  /// sound followed so far. A change of track and a seek both come as another
  /// sound.
  void follow(
    PlayingSound sound, {
    required Duration position,
    required bool playing,
  });

  void pause();
  void resume();
  void stop();
}

/// For a platform without a source: the levels stay unknown.
final class NoSoundLevels implements SoundLevels {
  const NoSoundLevels();

  @override
  Stream<StampedLevels> get levels => const Stream.empty();

  @override
  void follow(
    PlayingSound sound, {
    required Duration position,
    required bool playing,
  }) {}

  @override
  void pause() {}

  @override
  void resume() {}

  @override
  void stop() {}
}

final soundLevelsProvider = Provider<SoundLevels>(
  (ref) => const NoSoundLevels(),
);
