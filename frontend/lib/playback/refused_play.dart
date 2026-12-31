part of 'just_audio_engine.dart';

/// Plays one plugin player, pausing it when a play fails.
///
/// just_audio takes its `playing` flag back when the audio session answers no,
/// but keeps it when the activation throws (as on iOS), and its next play()
/// then does nothing.
class _RefusalReleasingPlayer {
  _RefusalReleasingPlayer(this._player);

  final ja.AudioPlayer _player;

  /// Which play() call turned the plugin's `playing` flag on.
  Object? _startedBy;

  /// [ja.AudioPlayer.play], pausing the player when it fails.
  Future<void> play() async {
    if (!_player.playing) _startedBy = Object();
    final startedBy = _startedBy;
    try {
      await _player.play();
    } catch (_) {
      // An old refusal can arrive after a pause and a new play. It must not
      // pause the new one.
      if (identical(_startedBy, startedBy)) {
        unawaited(
          _player.pause().catchError((Object _) {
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
}
