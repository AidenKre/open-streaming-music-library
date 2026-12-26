import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/playback/queue_order_manager.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/repositories/server_binding_repository.dart';

/// The stored queue with the track and position the next start goes back to.
/// Its writes run in the playback lane.
class SavedQueue {
  SavedQueue(this._queue, this._order, this._report);

  final QueueRepository _queue;
  final QueueOrderManager _order;
  final void Function(String task, Object error, StackTrace stack) _report;

  /// The saved entry while it cannot play, because streams cannot, and another
  /// entry or none is shown for it. Until it is reached or given up, no other
  /// place is saved.
  int? waitingItemId;

  /// Null when there is no queue, or none of its tracks is left.
  Future<QueueSessionSnapshot?> read() => _readFrom(_queue);

  /// The session of the saved queue in [queue], null as in [read].
  static Future<int?> sessionIdIn(QueueRepository queue) async =>
      (await _readFrom(queue))?.session.id;

  static Future<QueueSessionSnapshot?> _readFrom(QueueRepository queue) async {
    final saved = await queue.getActiveSessionSnapshot();
    return saved?.currentItem == null ? null : saved;
  }

  /// Makes [previous] the active queue again after the start of another one
  /// failed; null when there was none. Never fails: the error of the start is
  /// what the caller tells.
  Future<void> reactivate(int? previous) async {
    try {
      if (previous == null) return await _queue.deactivateAll();
      await _queue.activateSession(previous);
    } catch (_) {
      // At least the prepared session must not stay active (its discard skips
      // an active session); then the previous one is retried.
      try {
        await _queue.deactivateAll();
        if (previous != null) await _queue.activateSession(previous);
      } catch (_) {
        /* as above */
      }
    }
  }

  /// Gives the queue [sessionId], which is about to start at [current], the
  /// modes the player shows by now: they can have changed since it was written.
  /// A null [shuffle] leaves its order as it is. Returns [current] at its place
  /// in the order that gives.
  Future<QueuePlaybackEntry> takeModes(
    int sessionId,
    QueuePlaybackEntry current, {
    required QueueRepeatMode repeat,
    required bool? shuffle,
  }) async {
    final written = (await _queue.getSessionSnapshot(sessionId))?.session;
    if (written == null) return current;
    if (QueueRepeatMode.stored(written.repeatMode) != repeat) {
      await _queue.updateRepeatMode(sessionId, repeat);
    }
    if (shuffle == null || written.shuffleEnabled == shuffle) return current;
    await _order.storeShuffle(
      sessionId,
      enable: shuffle,
      playingItemId: () => current.itemId,
    );
    return await _queue.getPlaybackEntryForItem(sessionId, current.itemId) ??
        current;
  }

  /// Saves the place that is shown. A write that fails is reported and no
  /// more: the step around it goes on, and the next save writes the place.
  Future<void> savePlace(QueueSlice shown, Duration position) async {
    final QueueSlice(:sessionId, :currentItemId) = shown;
    if (sessionId == null || currentItemId == null) return;
    if (waitingItemId != null) return;
    try {
      await _queue.updatePlaybackCursor(
        sessionId: sessionId,
        currentItemId: currentItemId,
        positionMs: position.inMilliseconds,
      );
    } on BindingFencedException {
      // The reset fence deleted the binding: this session's cursor no longer
      // has a store to go to. A quiet no-op.
    } catch (error, stack) {
      _report('cursor save', error, stack);
    }
  }

  /// Adds [uuids] to the queue [sessionId] that is not shown yet, around its
  /// saved entry. Null when that is not the saved queue (any more).
  Future<StoredAddition?> add(
    int sessionId,
    List<String> uuids,
    EnqueuePosition position,
  ) async {
    final saved = await read();
    if (saved == null || saved.session.id != sessionId) return null;
    final savedItemId = saved.currentItem!.itemId;
    return _order.addEntries(
      sessionId,
      (playingItemId) =>
          store(sessionId, uuids, position, playingItemId: playingItemId),
      playingItemId: () => savedItemId,
      isShuffleOn: saved.session.shuffleEnabled,
    );
  }

  /// Stores [uuids] as entries of [sessionId]. They are described with it:
  /// when a title cannot be read, nothing is added and the add can be tried
  /// again.
  Future<StoredAddition> store(
    int sessionId,
    List<String> uuids,
    EnqueuePosition position, {
    required int playingItemId,
  }) async {
    final itemIds = await switch (position) {
      EnqueuePosition.next => _queue.prependManualItems(sessionId, uuids),
      EnqueuePosition.end => _queue.appendManualItems(sessionId, uuids),
    };
    final description = await describeQueueAddition(
      _queue,
      sessionId,
      itemIds,
      position,
      playingItemId: playingItemId,
    );
    return (itemIds: itemIds, description: description);
  }
}

/// The entries an add stored, and what it says of them.
typedef StoredAddition = ({List<int> itemIds, QueueAddition description});
