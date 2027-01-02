part of 'just_audio_engine.dart';

/// The [PreviewEngine] adapter: its own just_audio instance.
class JustAudioPreviewEngine implements PreviewEngine {
  JustAudioPreviewEngine(this._player, {void Function(String message)? log})
    : _log =
          log ??
          ((message) => developer.log(message, name: 'JustAudioPreviewEngine'));

  factory JustAudioPreviewEngine.create({
    ja.AudioPlayer Function({required bool handleInterruptions})? newPlayer,
    void Function(String message)? log,
  }) {
    final build =
        newPlayer ??
        ({required bool handleInterruptions}) =>
            ja.AudioPlayer(handleInterruptions: handleInterruptions);
    return JustAudioPreviewEngine(build(handleInterruptions: false), log: log);
  }

  final ja.AudioPlayer _player;
  final void Function(String message) _log;
  String? _token;

  /// Player errors can quote the URL and its token: never logged raw.
  void _logError(String what, Object error) =>
      _log(redactMediaToken('$what: $error', _token));

  @override
  Future<Duration?> load(Uri uri) async {
    _token = uri.queryParameters['access_token'];
    try {
      return await _player.setUrl(uri.toString());
    } catch (error) {
      _logError('preview load failed', error);
      throw const PreviewLoadFailed();
    }
  }

  /// A refused start can leave just_audio `playing` in silence.
  @override
  Future<void> play() async => unawaited(
    _attempt('play', _player.play).then((played) => played ? null : pause()),
  );

  @override
  Future<void> pause() => _attempt('pause', _player.pause);

  @override
  Future<void> seek(Duration position) =>
      _attempt('seek', () => _player.seek(position));

  @override
  Future<void> stop() => _attempt('stop', _player.stop);

  /// Whether [command] went through.
  Future<bool> _attempt(String name, Future<void> Function() command) async {
    try {
      await command();
      return true;
    } catch (error) {
      _logError('preview $name failed', error);
      return false;
    }
  }

  @override
  Stream<EngineTransportState> get transportStates =>
      _player.playerStateStream.map(
        (state) => EngineTransportState(
          state.playing,
          _processingFrom(state.processingState),
        ),
      );

  @override
  Stream<Duration> get positions => _player.positionStream;

  @override
  void dispose() {
    unawaited(_player.dispose());
  }
}
