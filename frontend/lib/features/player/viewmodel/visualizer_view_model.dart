import 'package:frontend/models/app/view_model.dart';
import 'package:frontend/models/sound_levels.dart';
import 'package:riverpod/riverpod.dart';

/// What the picture of the sound asks while it draws.
abstract interface class VisualizerCommands {
  /// Where in its track the sound is now.
  Duration positionNow();
}

/// Whether the track is heard now: only then does its picture move.
class VisualizerViewModel extends ViewModel<bool>
    implements VisualizerCommands {
  @override
  bool build() => throw UnimplementedError();

  @override
  Duration positionNow() => throw UnimplementedError();
}

final visualizerPlayingProvider =
    NotifierProvider.autoDispose<VisualizerViewModel, bool>(
      VisualizerViewModel.new,
    );

final visualizerCommandsProvider = Provider.autoDispose<VisualizerCommands>(
  (ref) => ref.watch(visualizerPlayingProvider.notifier),
);

/// The levels of the track that plays. The source of them computes only while
/// this is listened to.
final visualizerLevelsProvider = Provider.autoDispose<LevelBuffer>(
  (ref) => throw UnimplementedError(),
);
