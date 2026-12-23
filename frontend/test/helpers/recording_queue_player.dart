import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/playback/playback_target_resolver.dart';
import 'package:frontend/playback/queue_player.dart';

/// The audio player, faked: every activation succeeds and its session id is
/// recorded in [activated], and what is asked of one entry in [entryCalls]. A
/// fresh instance belongs to the provider scope that overrides
/// `queuePlayerProvider` with it:
/// `queuePlayerProvider.overrideWith(() => player)`.
class RecordingQueuePlayer extends QueuePlayer {
  final activated = <int>[];
  final entryCalls = <String>[];

  /// What a call on one entry throws after it was recorded.
  Error? entryError;

  @override
  AudioState build() => const AudioState();

  /// The queue is now at the entry [itemId].
  void moveTo(int itemId) => state = state.copyWith(
    queue: state.queue.copyWith(currentItemId: itemId),
  );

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
  Future<void> skipToTrack(int itemId) => _onEntry('skipTo $itemId');

  @override
  Future<void> removeFromQueue(int itemId) => _onEntry('remove $itemId');

  Future<void> _onEntry(String call) async {
    entryCalls.add(call);
    if (entryError case final error?) throw error;
  }
}
