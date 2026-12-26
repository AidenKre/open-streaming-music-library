import 'package:audio_service/audio_service.dart';

import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_state.dart';

/// What the media controls of the operating system can ask for.
abstract interface class MediaCommands {
  Future<void> play();
  Future<void> pause();
  Future<void> skipToNext();
  Future<void> skipToPrevious();
  Future<void> seek(Duration position);
  Future<void> stop();

  /// A press of a headset or media key.
  Future<void> click(MediaButton button);
}

/// Bridge between audio_service and the app.
/// Publishes now-playing/state to the OS (from the playback model) and
/// forwards OS input to the connected [MediaCommands]. Input that arrives while
/// none are connected does nothing.
class AudioServiceBridge extends BaseAudioHandler {
  MediaCommands? _commands;

  /// From now on OS input goes to [commands], and to no earlier ones.
  void connect(MediaCommands commands) => _commands = commands;

  /// Does nothing once newer commands are connected.
  void disconnect(MediaCommands commands) {
    if (identical(_commands, commands)) _commands = null;
  }

  /// Publishes now-playing. [duration] is the best known duration (the
  /// engine-measured one, else the catalog's); null = unknown, so the OS
  /// shows no duration rather than 0:00.
  void updateNowPlaying(TrackUI track, {Uri? artUri, Duration? duration}) {
    mediaItem.add(
      MediaItem(
        id: track.uuidId,
        title: trackTitleOrUnknown(track.title),
        artist: track.artist ?? '',
        album: track.album ?? '',
        duration: duration,
        artUri: artUri,
      ),
    );
  }

  void clearNowPlaying() {
    mediaItem.add(null);
  }

  /// Called by the queue player when playback state changes.
  void updatePlaybackState({
    required bool playing,
    required AudioProcessingState processingState,
    required Duration position,
  }) {
    playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          playing ? MediaControl.pause : MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {MediaAction.seek},
        androidCompactActionIndices: const [0, 1, 2],
        processingState: processingState,
        playing: playing,
        updatePosition: position,
      ),
    );
  }

  /// Maps our PlayerStatus to audio_service's AudioProcessingState.
  static AudioProcessingState processingStateFrom(PlayerStatus status) {
    return switch (status) {
      PlayerStatus.idle => AudioProcessingState.idle,
      PlayerStatus.loading => AudioProcessingState.loading,
      PlayerStatus.playing => AudioProcessingState.ready,
      PlayerStatus.paused => AudioProcessingState.ready,
    };
  }

  @override
  Future<void> play() async => await _commands?.play();

  @override
  Future<void> pause() async => await _commands?.pause();

  @override
  Future<void> skipToNext() async => await _commands?.skipToNext();

  @override
  Future<void> skipToPrevious() async => await _commands?.skipToPrevious();

  @override
  Future<void> seek(Duration position) async => await _commands?.seek(position);

  @override
  Future<void> stop() async => await _commands?.stop();

  /// Headset/media-key click. The default implementation toggles from the
  /// published OS state; route it to the app instead (media toggles from app
  /// state, next/previous skip).
  @override
  Future<void> click([MediaButton button = MediaButton.media]) async =>
      await _commands?.click(button);
}
