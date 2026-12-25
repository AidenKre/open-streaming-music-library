import 'dart:async';

import 'package:frontend/models/sound_bands.dart';
import 'package:frontend/models/sound_levels.dart';
import 'package:frontend/playback/playing_sound.dart';
import 'package:frontend/services/sound_levels/sound_levels.dart';

/// A source of levels that sends what the test tells it to.
class FakeSoundLevels implements SoundLevels {
  final _levels = StreamController<StampedLevels>.broadcast(sync: true);

  /// What it was told, oldest first.
  final calls = <String>[];

  /// The sounds it was told to follow, oldest first.
  final followed = <PlayingSound>[];

  /// Whether it computes, by what it was told.
  bool isRunning = false;

  /// What every call throws after it was recorded.
  Error? error;

  /// Runs inside [follow].
  void Function(PlayingSound sound)? onFollow;

  @override
  Stream<StampedLevels> get levels => _levels.stream;

  /// Sends [level] for every band at [place] of the sound [soundId].
  void send(int soundId, Duration place, double level) => _levels.add(
    StampedLevels(
      soundId: soundId,
      place: place,
      levels: BandLevels(List.filled(SoundBands.count, level)),
    ),
  );

  /// Says that it failed at the sound [soundId].
  void fail(int soundId, Object error) =>
      _levels.addError(SoundLevelsFailure(soundId, error));

  @override
  void follow(
    PlayingSound sound, {
    required Duration position,
    required bool playing,
  }) {
    followed.add(sound);
    _told(
      'follow ${sound.id} at ${position.inSeconds} s'
      '${playing ? '' : ', paused'}',
      isRunning: playing,
    );
    onFollow?.call(sound);
  }

  @override
  void pause() => _told('pause', isRunning: false);

  @override
  void resume() => _told('resume', isRunning: true);

  @override
  void stop() => _told('stop', isRunning: false);

  void _told(String call, {required bool isRunning}) {
    calls.add(call);
    this.isRunning = isRunning;
    if (error case final error?) throw error;
  }
}
