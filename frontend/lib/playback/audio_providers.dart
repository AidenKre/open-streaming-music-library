import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playing_sound.dart';
import 'package:frontend/playback/queue_player.dart';
import 'package:riverpod/riverpod.dart';

final queuePlayerProvider = NotifierProvider<QueuePlayer, AudioState>(
  QueuePlayer.new,
);

final currentTrackProvider = Provider<TrackUI?>(
  (ref) =>
      ref.watch(queuePlayerProvider.select((s) => s.playback.currentTrack)),
);

final audioPositionProvider = Provider<Duration>(
  (ref) => ref.watch(queuePlayerProvider.select((s) => s.playback.position)),
);

/// Whether the current track is heard now: not while it is paused or loads.
final audioIsHeardProvider = Provider<bool>(
  (ref) => ref.watch(
    queuePlayerProvider.select(
      (s) => s.playback.status == PlayerStatus.playing,
    ),
  ),
);

/// Best known duration; null = unknown (never zero).
final audioDurationProvider = Provider<Duration?>(
  (ref) => ref.watch(queuePlayerProvider.select((s) => s.playback.duration)),
);

/// Desired transport: what the play/pause control shows and toggles.
final audioPlayWhenReadyProvider = Provider<bool>(
  (ref) =>
      ref.watch(queuePlayerProvider.select((s) => s.playback.playWhenReady)),
);

final audioVolumeProvider = Provider<double>(
  (ref) => ref.watch(queuePlayerProvider.select((s) => s.playback.volume)),
);

final shuffleProvider = Provider<bool>(
  (ref) => ref.watch(queuePlayerProvider.select((s) => s.shuffle.shuffleOn)),
);

final repeatModeProvider = Provider<QueueRepeatMode>(
  (ref) => ref.watch(queuePlayerProvider.select((s) => s.queue.repeatMode)),
);

final queueCurrentPlayPositionProvider = Provider<int>(
  (ref) =>
      ref.watch(queuePlayerProvider.select((s) => s.queue.currentPlayPosition)),
);

final queueCurrentItemIdProvider = Provider<int?>(
  (ref) => ref.watch(queuePlayerProvider.select((s) => s.queue.currentItemId)),
);

/// How many tracks come after the current one; null without a queue.
final queueFollowingCountProvider = Provider<int?>(
  (ref) => ref.watch(queuePlayerProvider.select((s) => s.queue.followingCount)),
);

/// The sound the engine plays.
class PlayingSoundNotifier extends Notifier<PlayingSound?> {
  @override
  PlayingSound? build() {
    final engine = ref.watch(playbackEngineProvider);
    final changes = engine.playingSounds.listen((sound) => state = sound);
    ref.onDispose(changes.cancel);
    return engine.playingSound;
  }
}

final playingSoundProvider =
    NotifierProvider<PlayingSoundNotifier, PlayingSound?>(
      PlayingSoundNotifier.new,
    );
