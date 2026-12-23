part of 'just_audio_engine.dart';

/// Per player, the latest play() call that turned its `playing` flag on.
final Expando<Object> _flagTakers = Expando<Object>();

/// [ja.AudioPlayer.play], pausing the player when the play fails.
///
/// just_audio takes its `playing` flag back when the audio session answers no,
/// but keeps it when the activation throws (as on iOS), and its next play()
/// then does nothing.
Future<void> _playReleasingRefusal(ja.AudioPlayer player) async {
  if (!player.playing) _flagTakers[player] = Object();
  final taker = _flagTakers[player];
  try {
    await player.play();
  } catch (_) {
    // A later pause-then-play owns the flag: its playback is left alone.
    if (identical(_flagTakers[player], taker)) {
      unawaited(
        player.pause().catchError((Object _) {
          // No error text: it can quote a stream URL with its token.
          developer.log(
            'Pause after a failed play failed',
            name: 'RefusedPlay',
          );
        }),
      );
    }
    rethrow;
  }
}
