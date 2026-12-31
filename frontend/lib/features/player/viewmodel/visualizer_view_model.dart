import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/sound_levels.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/services/sound_levels/playing_levels.dart';
import 'package:riverpod/riverpod.dart';

/// What the picture of the sound asks while it draws.
abstract interface class VisualizerCommands {
  /// Where in its track the sound is now.
  Duration positionNow();
}

/// The levels of the track that plays. The source of them computes only while
/// this is listened to.
class VisualizerViewModel extends ViewModel<LevelBuffer>
    implements VisualizerCommands {
  @override
  LevelBuffer build() {
    // Listened to and not watched: to be built again would leave the levels
    // without a listener for a moment, which stops their source.
    final levels = ref.listen(
      playingLevelsProvider,
      (_, levels) => state = levels,
    );
    return levels.read();
  }

  @override
  Duration positionNow() => ref.read(playbackEngineProvider).position;
}

final visualizerLevelsProvider =
    NotifierProvider.autoDispose<VisualizerViewModel, LevelBuffer>(
      VisualizerViewModel.new,
    );

final visualizerCommandsProvider = Provider.autoDispose<VisualizerCommands>(
  (ref) => ref.watch(visualizerLevelsProvider.notifier),
);

/// Whether the track is heard now: only then does its picture move.
final visualizerPlayingProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(
    queuePlayerProvider.select(
      (player) => player.playback.status == PlayerStatus.playing,
    ),
  ),
);
