import 'dart:async';
import 'dart:math';

import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_target_resolver.dart';
import 'package:frontend/playback/queue_window.dart';
import 'package:frontend/repositories/queue_repository.dart';

/// The stretch of the stored queue that the engine holds, brought up to date
/// after the store has changed, where a move from it goes, and the move of the
/// engine that is still on its way. Its steps run in the playback lane.
class LoadedQueue {
  LoadedQueue(this._queue, this._engine, this._window, this._targets);

  final QueueRepository _queue;
  final PlaybackEngine _engine;
  final QueueWindow _window;
  final PlaybackTargetResolver _targets;

  /// The entry a stopped player stands on and the place in it. The engine then
  /// no longer counts: the entries it holds are not kept up to date, what it
  /// reports is not published, and the next command that needs it seeds it
  /// again. Only [refreshSources] goes on: that seed plays an entry from a file
  /// or a stream as the engine last had it. Null while it is seeded.
  ({int itemId, Duration position})? stopped;

  /// The item the last certain engine observation named: the engine's
  /// position belongs to it.
  int? settledItemId;

  /// Where a reseed of [item] resumes: a failed seek's position for its own
  /// item; where its sound ended, if it is [stopped]; the engine's when that
  /// belongs to [item] (the last settled one, or nothing settled yet); else the
  /// start.
  Duration resumePlaceOf(int item, [EngineCommandFailure? failure]) {
    if (failure != null &&
        failure.command == EngineCommand.seek &&
        failure.position != null &&
        failure.target?.itemId == item) {
      return failure.position!;
    }
    if (stopped case final stopped?) {
      return stopped.itemId == item ? stopped.position : Duration.zero;
    }
    return settledItemId == null || item == settledItemId
        ? _engine.position
        : Duration.zero;
  }

  /// The entry the engine stands on, null once it is [stopped].
  int? get currentItemId => stopped == null ? _engine.currentItemId : null;

  /// The newest seek, move to an entry, load or rebuild, until the audio
  /// player has done it, it has failed or another queue is loaded.
  Future<bool>? _move;

  /// Whether a move is on its way. The position that the engine reports is then
  /// not yet the wanted one.
  bool get isMoving => _move != null;

  /// Has the engine go to [position] in its entry, and does not wait until it
  /// is there.
  Future<void> seek(Duration position) async {
    await _engine.seek(position);
    _follow();
  }

  /// As [seek], to the start of the entry [itemId].
  Future<void> seekToItem(
    int itemId, {
    PlaybackTransitionCause cause = PlaybackTransitionCause.userSkip,
  }) async {
    await _engine.seekToItem(itemId, cause: cause);
    _follow();
  }

  /// The engine has been given a queue to load.
  void seeded() {
    stopped = null;
    _follow();
  }

  /// Has the engine build its streams again, [all] of them or the current one.
  Future<void> rebuildSources({required bool all}) async {
    await (all ? _engine.rebuildAllSources() : _engine.rebuildCurrentSource());
    _follow();
  }

  void _follow() {
    final applied = _move = _engine.whenApplied();
    unawaited(
      applied.whenComplete(() {
        if (identical(_move, applied)) _move = null;
      }),
    );
  }

  /// Moves a player that is [stopped] on [shown] to the entry the store has in
  /// its place, and returns that one. Null when [shown] is still queued, or
  /// nothing is.
  Future<QueueTrackEntry?> standOnStored(int sessionId, int? shown) async {
    if (shown != null &&
        await _queue.getPlaybackEntryForItem(sessionId, shown) != null) {
      return null;
    }
    final stored = await _queue.getSessionSnapshot(sessionId);
    final itemId = stored?.currentItem?.itemId;
    if (stored == null || itemId == null) return null;
    final entry = await _queue.getTrackForItem(sessionId, itemId);
    if (entry == null) return null;
    stopped = (
      itemId: itemId,
      position: Duration(milliseconds: stored.session.currentPositionMs),
    );
    return entry;
  }

  Future<List<QueuePlaybackEntry>> _stored(int sessionId) =>
      _queue.getPlaybackEntriesForItemIds(sessionId, _engine.loadedItemIds);

  Future<void> refreshMetadata(int sessionId) async {
    if (stopped != null) return;
    _engine.replaceLoadedEntriesMetadata(await _stored(sessionId));
  }

  /// A download was added or removed, or the server has another file: what
  /// plays from the other source by now is built again. A stream of the
  /// current item keeps the file it was made for.
  Future<void> refreshSources(int? sessionId) async {
    if (sessionId == null || _engine.loadedItemIds.isEmpty) return;
    await _engine.refreshLoadedSourcesForAvailabilityChanges(
      await _stored(sessionId),
    );
  }

  /// The entry that a move in [direction] from the entry [shown] goes to. The
  /// order is played as stored: a sync can have changed it before the player
  /// hears of that.
  Future<PlaybackTargetResolution> resolveMove(
    int sessionId,
    int? shown,
    PlayOrderDirection direction, {
    required QueueRepeatMode repeatMode,
    required bool offline,
  }) async {
    final stored = await _queue.getSessionSnapshot(sessionId);
    if (stored == null) return const PlaybackTargetResolution(null);
    final (:place, :isIncluded) = await _startOfMove(stored, shown, direction);
    return _targets.resolveAdvance(
      sessionId: sessionId,
      fromPlayPosition: place,
      includeStart: isIncluded,
      direction: direction,
      repeatMode: repeatMode,
      totalCount: stored.totalCount,
      offline: offline,
    );
  }

  /// The place a move counts from, and whether the entry there is itself the
  /// one to go to. When a sync has taken out [shown], or the entry the engine
  /// has played on into, that is the nearest loaded entry that is left.
  Future<({int place, bool isIncluded})> _startOfMove(
    QueueSessionSnapshot stored,
    int? shown,
    PlayOrderDirection direction,
  ) async {
    final loaded = stopped == null ? _engine.loadedItemIds : const <int>[];
    final playing = currentItemId;
    final places = {
      for (final e in await _queue.getPlaybackEntriesForItemIds(
        stored.session.id,
        {...loaded, ?shown, ?playing},
      ))
        e.itemId: e.playPosition,
    };
    final from = playing == null || places.containsKey(playing)
        ? shown
        : playing;
    if (places[from] case final place?) {
      return (place: place, isIncluded: false);
    }

    final isForward = direction == PlayOrderDirection.forward;
    final at = from == null ? -1 : loaded.indexOf(from);
    if (at >= 0) {
      int? placeOf(int itemId) => places[itemId];
      final before = loaded.take(at).map(placeOf).nonNulls.lastOrNull;
      if (before != null) return (place: before, isIncluded: !isForward);
      final after = loaded.skip(at + 1).map(placeOf).nonNulls.firstOrNull;
      if (after != null) return (place: after, isIncluded: isForward);
    }
    // Nothing near it is left. The sync has made the entry behind it the
    // current one, or at the end of the queue the last one that is left.
    return (
      place: stored.currentItem?.playPosition ?? 0,
      isIncluded: isForward != stored.isBeforeRemoved,
    );
  }

  /// Makes what is loaded behind [playing] what the store has there. What
  /// stays queued in the same order stays loaded.
  Future<void> replaceFuture(int sessionId, QueuePlaybackEntry playing) async {
    if (stopped != null) return;
    final future = await _queue.getPlaybackEntries(
      sessionId,
      startPlayPosition: playing.playPosition + 1,
      limit: QueueWindow.seedNextCount,
    );
    final loaded = _engine.loadedItemIds;
    final behind = loaded.sublist(loaded.indexOf(playing.itemId) + 1);
    final kept = _mostInSameOrder(behind, [for (final e in future) e.itemId]);
    await _takeOut(behind.where((itemId) => !kept.contains(itemId)));
    await _engine.addEntries(future);
    _window.replaceWindow(
      start: _window.windowStartPlayPosition ?? playing.playPosition,
      end: (future.lastOrNull ?? playing).playPosition + 1,
    );
  }

  /// Takes [itemIds], which are in play order, out of the engine.
  Future<void> _takeOut(Iterable<int> itemIds) async {
    // Last first: the engine then never prepares an entry about to go.
    for (final itemId in itemIds.toList().reversed) {
      await _engine.removeItem(itemId);
    }
  }

  /// The most entries of [held] that [wanted] has in the same order.
  Set<int> _mostInSameOrder(List<int> held, List<int> wanted) {
    final places = {
      for (final (place, itemId) in wanted.indexed) itemId: place,
    };
    // For each entry of [held], the longest such run that ends with it.
    final runs = <List<int>>[];
    var longest = const <int>[];
    for (final itemId in held) {
      final place = places[itemId];
      if (place == null) continue;
      var before = const <int>[];
      for (final run in runs) {
        if (run.length > before.length && places[run.last]! < place) {
          before = run;
        }
      }
      final run = [...before, itemId];
      runs.add(run);
      if (run.length > longest.length) longest = run;
    }
    return longest.toSet();
  }

  /// Loads [entries], one stretch of the store, around the [playing] entry,
  /// which plays on.
  Future<void> replaceAround(
    int playing,
    List<QueuePlaybackEntry> entries,
  ) async {
    if (stopped != null) return;
    await _engine.rebuildAroundCurrent(
      currentItemId: playing,
      entries: entries,
    );
    _window.replaceWindow(
      start: entries.first.playPosition,
      end: entries.last.playPosition + 1,
    );
  }

  /// Takes [removed] out, which are in play order and gone from the store.
  Future<void> remove(int sessionId, List<QueuePlaybackEntry> removed) async {
    if (stopped != null) return;
    await _takeOut([for (final entry in removed) entry.itemId]);
    // At once: a read that fails must not leave the window too long.
    _window.followRemoval([for (final entry in removed) entry.playPosition]);
    await refreshMetadata(sessionId);
  }

  /// Takes out what is gone from the store, loads what it has between the
  /// loaded entries, and leaves the rest, the playing entry included, as it is.
  /// That one has to be in the store.
  Future<void> removeDeleted(int sessionId) async {
    if (stopped != null) return;
    final stored = await _stored(sessionId);
    final places = {for (final e in stored) e.itemId: e.playPosition};
    await _takeOut(
      _engine.loadedItemIds.where((itemId) => !places.containsKey(itemId)),
    );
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
