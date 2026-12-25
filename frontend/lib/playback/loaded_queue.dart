import 'dart:math';

import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/queue_window.dart';
import 'package:frontend/repositories/queue_repository.dart';

/// The stretch of the stored queue that the engine holds, brought up to date
/// after the store has changed. Its steps run in the playback lane.
class LoadedQueue {
  LoadedQueue(this._queue, this._engine, this._window);

  final QueueRepository _queue;
  final PlaybackEngine _engine;
  final QueueWindow _window;

  Future<List<QueuePlaybackEntry>> _stored(int sessionId) =>
      _queue.getPlaybackEntriesForItemIds(sessionId, _engine.loadedItemIds);

  Future<void> refreshMetadata(int sessionId) async =>
      _engine.replaceLoadedEntriesMetadata(await _stored(sessionId));

  /// A download was added or removed, or the server has another file: what
  /// plays from the other source by now is built again. A stream of the
  /// current item keeps the file it was made for.
  Future<void> refreshSources(int? sessionId) async {
    if (sessionId == null || _engine.loadedItemIds.isEmpty) return;
    await _engine.refreshLoadedSourcesForAvailabilityChanges(
      await _stored(sessionId),
    );
  }

  /// Where a move in [direction] from the entry [shown] counts from, and
  /// whether the entry at that place is itself the one to go to.
  Future<({int place, bool isIncluded})> startOfMove(
    int sessionId,
    int? shown,
    PlayOrderDirection direction,
  ) => throw UnimplementedError();

  /// Loads what the store has behind [playing] in place of what was loaded
  /// there.
  Future<void> replaceFuture(int sessionId, QueuePlaybackEntry playing) async {
    final future = await _queue.getPlaybackEntries(
      sessionId,
      startPlayPosition: playing.playPosition + 1,
      limit: QueueWindow.seedNextCount,
    );
    await _engine.replaceFutureEntries(
      currentItemId: playing.itemId,
      entries: future,
    );
    _window.replaceWindow(
      start: _window.windowStartPlayPosition ?? playing.playPosition,
      end: (future.lastOrNull ?? playing).playPosition + 1,
    );
  }

  /// Takes [removed] out, which are in play order and gone from the store.
  Future<void> remove(int sessionId, List<QueuePlaybackEntry> removed) async {
    // Last first: the engine then never prepares an entry about to go.
    for (final entry in removed.reversed) {
      await _engine.removeItem(entry.itemId);
    }
    // At once: a read that fails must not leave the window too long.
    _window.followRemoval([for (final entry in removed) entry.playPosition]);
    await refreshMetadata(sessionId);
  }

  /// Takes out what is gone from the store, and leaves the rest, the playing
  /// entry included, as it is loaded. That one has to be in the store.
  Future<void> removeDeleted(int sessionId) async {
    final stored = await _stored(sessionId);
    final places = {for (final e in stored) e.itemId: e.playPosition};
    for (final itemId in _engine.loadedItemIds.reversed) {
      if (!places.containsKey(itemId)) await _engine.removeItem(itemId);
    }
    _engine.replaceLoadedEntriesMetadata(stored);
    final start = places.values.reduce(min);
    final end = places.values.reduce(max) + 1;
    // Entries read ahead by their old places can have left some out.
    await _engine.addEntries(
      await _queue.getPlaybackEntries(
        sessionId,
        startPlayPosition: start,
        limit: end - start,
      ),
    );
    _window.replaceWindow(start: start, end: end);
  }
}
