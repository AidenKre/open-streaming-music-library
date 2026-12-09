import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/playback/playback_target_resolver.dart';
import 'package:frontend/playback/queue_player.dart';

/// The audio player, faked: every activation succeeds and its session id is
/// recorded in [activated]. A fresh instance belongs to the provider scope
/// that overrides `queuePlayerProvider` with it:
/// `queuePlayerProvider.overrideWith(() => player)`.
class RecordingQueuePlayer extends QueuePlayer {
  final activated = <int>[];

  @override
  AudioState build() => const AudioState();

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
}
