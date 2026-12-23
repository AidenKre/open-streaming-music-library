import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/now_playing_publisher.dart';
import 'package:frontend/playback/queue_player.dart';
import 'package:frontend/playback/queue_warm_listener.dart';
import 'package:frontend/services/history/listen_recorder.dart';
import 'package:frontend/services/lastfm/lastfm_now_playing.dart';
import 'package:frontend/services/session_readiness.dart';
import 'package:riverpod/riverpod.dart';

/// Composition-root wiring for playback: binds the OS media
/// session's input (audio_service bridge callbacks, including generic media
/// button clicks) to [QueuePlayer] with an owner token, and unbinds on
/// disposal. Kept alive for the whole provider scope by `ref.listenManual`
/// in `_FrontendState.initState`, so a reset (new keyed scope) binds a fresh
/// one and the old scope's disposal can't clear it.
///
/// Binding never builds the playback model; the first OS command does, and
/// queue restore waits for the session.
/// The playback observers (OS now-playing, queue warm, listen recording)
/// are kept alive from
/// the session-ready signal on, which is also when they first build the
/// model.
class PlaybackWiring {
  PlaybackWiring._();
}

/// A press of a headset or media key. What `media` toggles is decided from the
/// state of [player], never from what the OS was last told.
Future<void> _click(QueuePlayer player, MediaButton button) => switch (button) {
  MediaButton.media => player.togglePlayPause(),
  MediaButton.next => player.skipNext(),
  MediaButton.previous => player.skipPrevious(),
};

final playbackWiringProvider = Provider<PlaybackWiring>((ref) {
  final bridge = ref.read(audioServiceProvider);
  final wiring = PlaybackWiring._();
  QueuePlayer player() => ref.read(queuePlayerProvider.notifier);
  bridge.bindCallbacks(
    owner: wiring,
    onPlay: () => player().resume(),
    onPause: () => player().pause(),
    onSkipToNext: () => player().skipNext(),
    onSkipToPrevious: () => player().skipPrevious(),
    onSeek: (position) => player().seek(position),
    onStop: () => player().stop(),
    onClick: (button) => _click(player(), button),
  );
  ref.onDispose(() => bridge.clearCallbacks(wiring));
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
