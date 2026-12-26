import 'dart:async';

import 'package:audio_service/audio_service.dart';

import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_engine.dart';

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
/// none are connected does nothing, but for a press of Play before the first
/// ones: it may be what started the app, so they are given it.
class AudioServiceBridge extends BaseAudioHandler {
  MediaCommands? _commands;

  /// Whether a press of Play waits for the first connection; null once there
  /// was one.
  bool? _playWaits = false;

  /// From now on OS input goes to [commands], and to no earlier ones.
  void connect(MediaCommands commands) {
    _commands = commands;
    final waits = _playWaits ?? false;
    _playWaits = null;
    if (waits) unawaited(commands.play());
  }

  void _waitToPlay(bool wanted) {
    if (_playWaits != null) _playWaits = wanted;
  }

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

  /// What the system is told of [state]. On `idle` it takes the media
  /// controls away, so that is told only after a Stop or without a queue.
  static AudioProcessingState processingStateFrom(AudioState state) {
    final playback = state.playback;
    return switch (playback.status) {
      PlayerStatus.loading => AudioProcessingState.loading,
      PlayerStatus.playing || PlayerStatus.paused => AudioProcessingState.ready,
      PlayerStatus.idle
          when state.queue.sessionId == null || playback.isStopped =>
        AudioProcessingState.idle,
      PlayerStatus.idle
          when playback.processing == EngineProcessingState.completed =>
        AudioProcessingState.completed,
      // A source failed, with play still wanted or not.
      PlayerStatus.idle when playback.playWhenReady =>
        AudioProcessingState.loading,
      PlayerStatus.idle => AudioProcessingState.ready,
    };
  }

  @override
  Future<void> play() async {
    _waitToPlay(true);
    await _commands?.play();
  }

  @override
  Future<void> pause() async {
    _waitToPlay(false);
    await _commands?.pause();
  }

  @override
  Future<void> skipToNext() async => await _commands?.skipToNext();

  @override
  Future<void> skipToPrevious() async => await _commands?.skipToPrevious();

  @override
  Future<void> seek(Duration position) async => await _commands?.seek(position);

  @override
  Future<void> stop() async {
    _waitToPlay(false);
    await _commands?.stop();
  }

  /// Headset/media-key click. The default implementation toggles from the
  /// published OS state; route it to the app instead (media toggles from app
  /// state, next/previous skip).
  @override
  Future<void> click([MediaButton button = MediaButton.media]) async {
    if (button == MediaButton.media) _waitToPlay(true);
    await _commands?.click(button);
  }
}
