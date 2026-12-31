import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_focus.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_service_bridge.dart';
import 'package:frontend/playback/now_playing_publisher.dart';
import 'package:frontend/playback/preview_player.dart';
import 'package:frontend/playback/queue_player.dart';
import 'package:frontend/playback/queue_warm_listener.dart';
import 'package:frontend/services/history/listen_recorder.dart';
import 'package:frontend/services/lastfm/lastfm_now_playing.dart';
import 'package:frontend/services/session_readiness.dart';
import 'package:riverpod/riverpod.dart';

/// Composition-root wiring for playback: takes the OS media session's input
/// to [QueuePlayer], or a pause to a sounding preview, from its connection to
/// the audio_service bridge until its disposal. Kept alive for the whole
/// provider scope by `ref.listenManual` in `_FrontendState.initState`, so a
/// reset (new keyed scope) connects a fresh one and the old scope's disposal
/// can't disconnect it.
///
/// Connecting never builds the playback model; the first OS command does, and
/// queue restore waits for the session.
/// The playback observers (OS now-playing, queue warm, listen recording)
/// are kept alive from
/// the session-ready signal on, which is also when they first build the
/// model.
class PlaybackWiring implements MediaCommands {
  PlaybackWiring._(this._ref);
  final Ref _ref;

  QueuePlayer get _player => _ref.read(queuePlayerProvider.notifier);

  @override
  Future<void> play() => _player.resume();

  /// The preview player while a preview has the output and sounds or loads;
  /// else null. A command that is meant to pause is then for it: the queue is
  /// paused already, and would take the output back.
  PreviewPlayer? get _soundingPreview =>
      _ref.read(audioFocusProvider).holder == AudioOutput.preview &&
          previewIsActive(_ref.read(previewPlayerProvider).status)
      ? _ref.read(previewPlayerProvider.notifier)
      : null;

  @override
  Future<void> pause() => _soundingPreview?.pause() ?? _player.pause();

  @override
  Future<void> skipToNext() => _player.skipNext();

  @override
  Future<void> skipToPrevious() => _player.skipPrevious();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> stop() => _player.stop();

  /// What `media` toggles is decided from the state of the player, never from
  /// what the OS was last told.
  @override
  Future<void> click(MediaButton button) => switch (button) {
    MediaButton.media => _soundingPreview?.pause() ?? _player.togglePlayPause(),
    MediaButton.next => _player.skipNext(),
    MediaButton.previous => _player.skipPrevious(),
  };
}

final playbackWiringProvider = Provider<PlaybackWiring>((ref) {
  final bridge = ref.read(audioServiceProvider);
  final wiring = PlaybackWiring._(ref);
  bridge.connect(wiring);
  ref.onDispose(() => bridge.disconnect(wiring));
  unawaited(
    ref.read(sessionReadinessProvider).ready.then((_) {
      if (!ref.mounted) return;
      ref.listen(nowPlayingPublisherProvider, (_, _) {});
      ref.listen(queueWarmListenerProvider, (_, _) {});
      // Last.fm Now Playing; reads nothing until a track plays.
      ref.listen(lastfmNowPlayingProvider, (_, _) {});
      // Listen accounting starts behind its startup barrier.
      ref.listen(listenRecorderProvider, (_, _) {});
      unawaited(ref.read(listenRecorderProvider).start());
    }),
  );
  return wiring;
});
