import 'package:frontend/features/player/viewmodel/player_commands.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

/// The position to show, in whole seconds: the finger's during a drag, the
/// target after its release, else the player's. Zero while nothing plays.
///
/// The target is given up once the player is within 1.5 s of it, when the seek
/// fails and when another track plays.
class PlayerPositionViewModel extends ViewModel<Duration>
    implements SeekCommands {
  @override
  Duration build() => throw UnimplementedError();

  @override
  void startSeek() => throw UnimplementedError();

  @override
  void dragSeek(Duration position) => throw UnimplementedError();

  @override
  void releaseSeek() => throw UnimplementedError();
}

final playerPositionProvider =
    NotifierProvider<PlayerPositionViewModel, Duration>(
      PlayerPositionViewModel.new,
    );

final seekCommandsProvider = Provider<SeekCommands>(
  (ref) => ref.watch(playerPositionProvider.notifier),
);
