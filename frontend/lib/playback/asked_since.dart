part of 'queue_player.dart';

/// What has been asked of the player since something was reported or pressed.
extension AskedSince on QueuePlayer {
  /// Whether an advance the engine reported plays when the lane carries it
  /// out: the newest pause or play run in the lane since the report decides;
  /// with none, what held at the report ([atReport]).
  bool _advancePlays({required int commandsAtReport, required bool atReport}) =>
      _transportCommands == commandsAtReport ? atReport : _newestCommandPlays;

  /// Takes a press of Play that cannot run yet. The call it returns plays the
  /// shown queue, unless a list was asked for, or playing was started or ended,
  /// after the press.
  Future<void> Function() holdPlay() {
    final request = _requestRevision;
    var commands = 0;
    // Read in the lane: behind what was asked for before the press.
    unawaited(_serialize(() async => commands = _transportCommands));
    return () => resumeIf(
      () => request == _requestRevision && commands == _transportCommands,
    );
  }
}
