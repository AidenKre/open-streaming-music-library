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

  /// What a call on one entry throws after it was recorded.
  Error? entryError;

  /// What a Next, Previous, Shuffle or Repeat throws after it was recorded.
  Error? transportError;

  /// Whether a jump to an entry finds one that can play.
  bool canPlayEntries = true;

  /// The transport commands, oldest first; a seek with its milliseconds.
  final calls = <String>[];

  /// The queue entry each seek was made for, oldest first.
  final soughtEntries = <int?>[];

  /// What the next seeks answer with, for one that fails or takes its time.
  Future<void>? seekAnswer;

  @override
  AudioState build() => _initial;

  void report(AudioState reported) => state = reported;

  /// The queue is now at the entry [itemId].
  void moveTo(int itemId) => state = state.copyWith(
    queue: state.queue.copyWith(currentItemId: itemId),
  );

  @override
  Future<ActivationResult> activatePreparedSession(
    int sessionId,
    PlaybackTarget target, {
    required int requestRevision,
    required bool followsShuffle,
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
  Future<void> seek(Duration requested, {int? onItemId}) {
    soughtEntries.add(onItemId);
    calls.add('seek ${requested.inMilliseconds}');
    return seekAnswer ?? Future.value();
  }

  @override
  Future<void> skipNext() => _transport('next');

  @override
  Future<void> skipPrevious() => _transport('previous');

  @override
  Future<bool> skipToTrack(int itemId) async {
    await _onEntry('skipTo $itemId');
    return canPlayEntries;
  }

  @override
  Future<void> toggleShuffle() => _transport('shuffle');

  @override
  Future<void> cycleQueueRepeatMode() => _transport('repeat');

  @override
  Future<void> removeFromQueue(int itemId) => _onEntry('remove $itemId');

  /// What the next Clears answer with; null, as when there is nothing to clear,
  /// without one.
  Future<ClearedQueue?>? clearAnswer;

  /// What was put back, oldest first.
  final restored = <ClearedQueue>[];

  @override
  Future<ClearedQueue?> clearManual() {
    calls.add('clear');
    return clearAnswer ?? Future.value();
  }

  @override
  Future<void> restoreCleared(ClearedQueue cleared) {
    restored.add(cleared);
    return _onEntry('restore');
  }

  @override
  Future<void> setVolume(double volume) async => calls.add('volume $volume');

  Future<void> _transport(String call) async {
    calls.add(call);
    if (transportError case final error?) throw error;
  }

  Future<void> _onEntry(String call) async {
    calls.add(call);
    if (entryError case final error?) throw error;
  }
}
