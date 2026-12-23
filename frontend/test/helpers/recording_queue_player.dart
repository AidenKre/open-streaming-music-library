import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/playback/playback_target_resolver.dart';
import 'package:frontend/playback/queue_player.dart';

/// The audio player, faked: every activation succeeds and its session id is
/// recorded in [activated], and every transport command is recorded in [calls]
/// and changes nothing. It plays what the test hands to [report]. A fresh
/// instance belongs to the provider scope that overrides `queuePlayerProvider`
/// with it: `queuePlayerProvider.overrideWith(() => player)`.
class RecordingQueuePlayer extends QueuePlayer {
  RecordingQueuePlayer([this._initial = const AudioState()]);

  final AudioState _initial;
  final activated = <int>[];

  /// The transport commands, oldest first; a seek with its milliseconds.
  final calls = <String>[];

  /// What the next seeks fail with, if anything.
  Object? seekError;

  @override
  AudioState build() => _initial;

  void report(AudioState reported) => state = reported;

  @override
  Future<ActivationResult> activatePreparedSession(
    int sessionId,
    PlaybackTarget target, {
    required bool autoPlay,
    required int requestRevision,
  }) async {
    activated.add(sessionId);
    return ActivationResult.accepted;
  }

  @override
  Future<void> reportIssues(
    Iterable<Object?> issues, {
    bool publish = true,
  }) async {}

  @override
  Future<void> togglePlayPause() async => calls.add('toggle');

  @override
  Future<void> resume() async => calls.add('resume');

  @override
  Future<void> pause() async => calls.add('pause');

  @override
  Future<void> stop() async => calls.add('stop');

  @override
  Future<void> seek(Duration requested) async {
    calls.add('seek ${requested.inMilliseconds}');
    if (seekError case final error?) {
      Error.throwWithStackTrace(error, StackTrace.current);
    }
  }

  @override
  Future<void> skipNext() async => calls.add('next');

  @override
  Future<void> skipPrevious() async => calls.add('previous');

  @override
  Future<void> skipToTrack(int itemId) async => calls.add('skipTo $itemId');

  @override
  Future<void> toggleShuffle() async => calls.add('shuffle');

  @override
  Future<void> cycleQueueRepeatMode() async => calls.add('repeat');

  @override
  Future<void> removeFromQueue(int itemId) async => calls.add('remove $itemId');

  @override
  Future<void> setVolume(double volume) async => calls.add('volume $volume');
}
