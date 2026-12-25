import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/models/sound_levels.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playing_sound.dart';
import 'package:frontend/services/allowed_motion.dart';
import 'package:frontend/services/app_lifecycle_service.dart';
import 'package:frontend/services/sound_levels/sound_levels.dart';
import 'package:riverpod/riverpod.dart';

typedef _Playing = ({
  PlayingSound sound,
  bool isHeard,

  /// The engine and the queue are at the same item. One of them moves first.
  bool isCurrent,
});

/// Null while no levels may be computed or nothing is in the player.
final _playingProvider = Provider.autoDispose<_Playing?>((ref) {
  final mayDraw = ref.watch(
    allowedMotionProvider.select((allowed) => allowed.visualizer),
  );
  if (!mayDraw || !ref.watch(appIsInFrontProvider)) return null;
  final sound = ref.watch(playingSoundProvider);
  final itemId = ref.watch(queueCurrentItemIdProvider);
  if (sound == null || itemId == null) return null;
  return (
    sound: sound,
    isHeard: ref.watch(
      queuePlayerProvider.select(
        (player) => player.playback.status == PlayerStatus.playing,
      ),
    ),
    isCurrent: itemId == sound.itemId,
  );
});

/// The levels of the track that plays, empty while they are unknown.
class PlayingLevels extends Notifier<LevelBuffer> {
  late SoundLevels _source;

  /// What the source was told last; null while it is stopped.
  _Playing? _followed;
  LevelBuffer _levels = const LevelBuffer.empty();
  bool _isCurrent = false;
  bool _isRead = false;

  /// The sound the source failed at. It is tried again with the next one.
  int? _failedId;

  @override
  LevelBuffer build() {
    _source = ref.watch(soundLevelsProvider);
    _failedId = null;
    _isRead = true;
    final sent = _source.levels.listen(_add, onError: _failed);
    ref
      ..listen(_playingProvider, (_, playing) => _changed(playing))
      ..onCancel(() {
        _isRead = false;
        _stop();
        scheduleMicrotask(_readingChanged);
      })
      ..onResume(() {
        _isRead = true;
        scheduleMicrotask(_readingChanged);
      })
      ..onDispose(() {
        unawaited(sent.cancel());
        _stop();
      });
    _follow(ref.read(_playingProvider));
    return _shown;
  }

  LevelBuffer get _shown => _isCurrent ? _levels : const LevelBuffer.empty();

  /// Runs after the callbacks of [ref], which may neither read nor publish.
  void _readingChanged() {
    if (!ref.mounted) return;
    if (_isRead) _follow(ref.read(_playingProvider));
    state = _shown;
  }

  void _changed(_Playing? playing) {
    if (!_isRead) return;
    _follow(playing);
    state = _shown;
  }

  void _follow(_Playing? playing) {
    _isCurrent = playing?.isCurrent ?? false;
    if (playing == null) return _stop();
    final (:sound, :isHeard, isCurrent: _) = playing;
    if (sound.id == _failedId) return;
    final before = _followed;
    if (before == null && !isHeard) return;
    _followed = playing;
    if (before?.sound.id != sound.id) {
      _levels = const LevelBuffer.empty();
      final position = ref.read(playbackEngineProvider).position;
      _tell(() => _source.follow(sound, position: position, playing: isHeard));
    } else if (before?.isHeard != isHeard) {
      _tell(isHeard ? _source.resume : _source.pause);
    }
  }

  void _stop() {
    if (_followed == null) return;
    _followed = null;
    _levels = const LevelBuffer.empty();
    _tell(_source.stop);
  }

  void _tell(void Function() call) {
    try {
      call();
    } catch (error) {
      _giveUp(error);
    }
  }

  void _add(StampedLevels levels) {
    if (levels.soundId != _followed?.sound.id) return;
    _levels = _levels.add(levels);
    state = _shown;
  }

  void _failed(Object error) {
    if (error is SoundLevelsFailure) {
      if (error.soundId != _followed?.sound.id) return;
      _giveUp(error.error);
    } else {
      _giveUp(error);
    }
    if (_isRead) state = _shown;
  }

  void _giveUp(Object error) {
    // The text of the error can quote the address and its token.
    developer.log(
      'The source of the sound levels failed: ${error.runtimeType}',
      name: 'PlayingLevels',
    );
    _failedId = _followed?.sound.id ?? _failedId;
    _stop();
  }
}

/// The source runs only while this is listened to.
final playingLevelsProvider =
    NotifierProvider.autoDispose<PlayingLevels, LevelBuffer>(PlayingLevels.new);
