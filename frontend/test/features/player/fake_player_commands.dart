import 'dart:ui' show Rect;

import 'package:frontend/features/player/player_viewmodel.dart';

/// Records every command a view of the player sends, for widget tests that
/// override `playerCommandsProvider`.
class FakePlayerCommands implements PlayerCommands {
  final calls = <String>[];

  @override
  void togglePlayPause() => calls.add('toggle');

  @override
  void skipNext() => calls.add('next');

  @override
  void skipPrevious() => calls.add('previous');

  @override
  void toggleShuffle() => calls.add('shuffle');

  @override
  void cycleRepeat() => calls.add('repeat');

  @override
  void setVolume(double volume) => calls.add('volume $volume');

  @override
  void startSeek() => calls.add('start seek');

  @override
  void dragSeek(Duration position) =>
      calls.add('drag ${position.inMilliseconds}');

  @override
  void releaseSeek() => calls.add('release seek');

  @override
  void cancelSeek() => calls.add('cancel seek');

  @override
  void tapMiniPlayer() => calls.add('mini player');

  @override
  void pressNowPlaying() => calls.add('now playing');

  @override
  void pressGoToAlbum() => calls.add('album');

  @override
  void pressGoToArtist() => calls.add('artist');

  @override
  void pressMore(Rect anchor) => calls.add('more $anchor');
}
