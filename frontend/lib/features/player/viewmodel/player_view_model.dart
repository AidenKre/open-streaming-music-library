import 'dart:ui' show Rect;

import 'package:frontend/features/player/viewmodel/player_commands.dart';
import 'package:frontend/features/player/viewmodel/player_state.dart';
import 'package:frontend/models/app/view_model.dart';
import 'package:riverpod/riverpod.dart';

class PlayerViewModel extends ViewModel<PlayerState> implements PlayerCommands {
  @override
  PlayerState build() => throw UnimplementedError();

  @override
  void togglePlayPause() => throw UnimplementedError();

  @override
  void skipNext() => throw UnimplementedError();

  @override
  void skipPrevious() => throw UnimplementedError();

  @override
  void toggleShuffle() => throw UnimplementedError();

  @override
  void cycleRepeat() => throw UnimplementedError();

  @override
  void setVolume(double volume) => throw UnimplementedError();

  @override
  void startSeek() => throw UnimplementedError();

  @override
  void dragSeek(Duration position) => throw UnimplementedError();

  @override
  void releaseSeek() => throw UnimplementedError();

  @override
  void tapMiniPlayer() => throw UnimplementedError();

  @override
  void pressNowPlaying() => throw UnimplementedError();

  @override
  void pressMore(Rect anchor) => throw UnimplementedError();
}

final playerStateProvider = NotifierProvider<PlayerViewModel, PlayerState>(
  PlayerViewModel.new,
);

final playerCommandsProvider = Provider<PlayerCommands>(
  (ref) => ref.watch(playerStateProvider.notifier),
);
