import 'dart:ui' show Rect;

/// Dragging the place in the current track. While the track cannot be sought
/// in, no drag starts or moves and nothing is sent.
abstract interface class SeekCommands {
  /// Holds the shown position where it is until [releaseSeek] or [cancelSeek].
  void startSeek();

  /// Shows [position] and sends nothing. Ignored without a [startSeek] on the
  /// same track.
  void dragSeek(Duration position);

  /// Sends one seek, to the position of the last [dragSeek], and holds the
  /// shown position there until the player gets near it. While an earlier seek
  /// runs it waits, and a later release takes its place. Sends nothing when
  /// nothing was dragged or another track plays by now.
  void releaseSeek();

  /// Gives up the drag and sends nothing: the shown position follows the player
  /// again. For a drag that is taken away, or whose view goes away.
  void cancelSeek();
}

/// What the user can do with the player, wherever it is shown.
abstract interface class PlayerCommands implements SeekCommands {
  void togglePlayPause();

  void skipNext();

  void skipPrevious();

  void toggleShuffle();

  /// Goes from off to all, to one and back to off.
  void cycleRepeat();

  /// [volume] is between 0 and 1.
  void setVolume(double volume);

  /// Opens the full player.
  void tapMiniPlayer();

  /// Opens the full player.
  void pressNowPlaying();

  /// Opens the album of the current track, if it has one.
  void pressGoToAlbum();

  /// Opens the artist of the current track, if it has one.
  void pressGoToArtist();

  /// Opens the item menu of the current track at [anchor], if one plays.
  void pressMore(Rect anchor);
}
