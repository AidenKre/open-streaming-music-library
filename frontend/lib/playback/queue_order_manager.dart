import 'dart:math';

import 'package:collection/collection.dart';
import 'package:frontend/repositories/queue_repository.dart';

class QueueOrderManager {
  final QueueRepository _queueRepo;
  final Random _random;

  QueueOrderManager(this._queueRepo, [Random? random])
    : _random = random ?? Random();

  static List<int> shuffleItems(List<int> itemIds, [Random? random]) {
    final shuffled = List<int>.from(itemIds);
    shuffled.shuffle(random ?? Random());
    return shuffled;
  }

  /// The full initial shuffled order of [canonical]: a uniformly random member
  /// first (the injected generator's first draw), then a random permutation of
  /// all the others. Duplicates are kept; [canonical] is never mutated.
  List<T> initializeShuffled<T>(List<T> canonical) {
    if (canonical.isEmpty) return <T>[];
    final firstIndex = _random.nextInt(canonical.length);
    final rest = <T>[
      for (var i = 0; i < canonical.length; i++)
        if (i != firstIndex) canonical[i],
    ]..shuffle(_random);
    return [canonical[firstIndex], ...rest];
  }

  /// Whether the main items of [entries] are in canonical order (manual items
  /// are ignored).
  static bool _mainOrderIsCanonical(
    List<QueuePlaybackEntry> entries,
    List<int> canonicalMainIds,
  ) {
    final mainIds = [
      for (final e in entries)
        if (e.queueType == QueueItemTypes.main) e.itemId,
    ];
    if (mainIds.length != canonicalMainIds.length) return false;
    for (var i = 0; i < mainIds.length; i++) {
      if (mainIds[i] != canonicalMainIds[i]) return false;
    }
    return true;
  }

  /// The shuffle-off order: the whole
  /// play order of [sessionId] returns to its original (canonical) order,
  /// behind and ahead of the current item. The current item keeps playing and
  /// simply sits at its original position, so Previous walks back through the
  /// original order. The canonical order is the source's order: album/artist
  /// track order, the track list or search result order, the query's sort
  /// order, and a future playlist's order (`queue_session_items.position` of
  /// the `main` items).
  ///
  /// Queued items (Play next / Add to queue, `manual` items, not part of the
  /// canonical order): each stays right after the main item it followed in
  /// the play order, whether already played, current, or still ahead; manual
  /// items before any main item stay first. Item ids are the identity, so
  /// duplicated tracks go back to their own positions. No item is ever
  /// dropped.
  ///
  /// Returns false, writing nothing, when the main items are already
  /// canonical (the manual placement is then already right).
  ///
  /// Cases (album a b c d e; queued items x, y):
  ///
  ///   play order before (situation)         | after          | current
  ///   --------------------------------------+----------------+-------------
  ///   a c e b d (heard a then c)            | a b c d e      | c (index 2)
  ///   c a e b d                             | a b c d e      | a (index 0)
  ///   c x ... (x via Play next at c)        | a b c x d e    | c or x
  ///   x, y via Add to queue at c            | a b c x y d e  | -
  ///   d x b y e a c (x after d, y after b)  | a b y c d x e  | b (index 1)
  ///   e a c x d b (x queued at c, then      | a b c x d e    | e (index 5)
  ///     went back to e)                     |                |
  ///   d b x y e a c (x followed b)          | a b x y c d e  | x (index 2)
  Future<bool> restoreCanonicalOrder(int sessionId) async {
    final entries = await _queueRepo.getPlaybackEntries(sessionId);
    final canonicalMainIds = await _queueRepo.getCanonicalItemIds(sessionId);
    if (_mainOrderIsCanonical(entries, canonicalMainIds)) return false;

    final leading = <int>[];
    final groups = <int, List<int>>{};
    int? lastMain;
    for (final entry in entries) {
      if (entry.queueType == QueueItemTypes.main) {
        lastMain = entry.itemId;
      } else if (lastMain == null) {
        leading.add(entry.itemId);
      } else {
        groups.putIfAbsent(lastMain, () => <int>[]).add(entry.itemId);
      }
    }

    await _queueRepo.replacePlayOrder(sessionId, [
      ...leading,
      for (final id in canonicalMainIds) ...[id, ...?groups[id]],
    ]);
    return true;
  }

  /// Takes those of [itemIds] that are still to play after the playing entry
  /// out of [sessionId] and returns them in play order. The others and the
  /// order of what remains are left alone.
  Future<List<QueuePlaybackEntry>> removeAhead(
    int sessionId,
    List<int> itemIds, {
    required int Function() playingItemId,
  }) => _aroundPlaying(playingItemId, (playingId) async {
    final playing = await _queueRepo.getPlaybackEntryForItem(
      sessionId,
      playingId,
    );
    if (playing == null) return const [];
    final entries = await _queueRepo.getPlaybackEntriesForItemIds(
      sessionId,
      itemIds,
    );
    final ahead = entries
        .where((entry) => entry.playPosition > playing.playPosition)
        .sortedBy((entry) => entry.playPosition);
    await _queueRepo.removeItems(sessionId, [
      for (final entry in ahead) entry.itemId,
    ]);
    return ahead;
  });

  /// Takes the entry [itemId], played or still to play, out of [sessionId] and
  /// returns it; null when it is the playing one or not in the queue.
  Future<QueuePlaybackEntry?> removeUnlessPlaying(
    int sessionId,
    int itemId, {
    required int Function() playingItemId,
  }) => _aroundPlaying(playingItemId, (playingId) async {
    if (itemId == playingId) return null;
    final entry = await _queueRepo.getPlaybackEntryForItem(sessionId, itemId);
    if (entry != null) await _queueRepo.removeItem(sessionId, itemId);
    return entry;
  });

  /// Adds entries to [sessionId] with [add], which is handed the playing entry
  /// they go behind, rebuilds the play order around that one and returns what
  /// [add] gives: null when it added none, and then nothing changes.
  Future<T?> addEntries<T extends Object>(
    int sessionId,
    Future<T?> Function(int playingItemId) add, {
    required int Function() playingItemId,
    required bool isShuffleOn,
  }) => _aroundPlaying(playingItemId, (playingId) async {
    final added = await add(playingId);
    if (added == null) return null;
    await rebuildEffectiveOrder(
      sessionId,
      currentItemId: playingId,
      preserveShuffledMainFuture: isShuffleOn,
      isShuffleOn: isShuffleOn,
    );
    return added;
  });

  /// Stores that shuffle is on or off and the play order that gives, in one
  /// transaction, and returns the playing entry. On, what follows that entry in
  /// [orderBefore] is shuffled; off, see [restoreCanonicalOrder].
  Future<int> storeShuffle(
    int sessionId, {
    required bool enable,
    required List<int> orderBefore,
    required int Function() playingItemId,
  }) => _aroundPlaying(playingItemId, (playingId) async {
    await _queueRepo.updateShuffleEnabled(sessionId, enable);
    if (enable) {
      await rebuildEffectiveOrder(
        sessionId,
        currentItemId: playingId,
        preserveShuffledMainFuture: false,
        isShuffleOn: true,
        orderBefore: orderBefore,
      );
    } else {
      await restoreCanonicalOrder(sessionId);
    }
    return playingId;
  });

  /// Runs [edit], which writes the queue around the playing entry it is
  /// handed, as one transaction: when it fails, the queue is as it was, and no
  /// outside reader sees it half written. The engine can move on while the
  /// transaction waits to begin and while [edit] writes, so [playingItemId] is
  /// read inside it, before and after. When another entry plays by then,
  /// everything is undone and [edit] runs again with that one.
  Future<T> _aroundPlaying<T>(
    int Function() playingItemId,
    Future<T> Function(int playingId) edit,
  ) async {
    while (true) {
      try {
        return await _queueRepo.writeAtomically(() async {
          final playingId = playingItemId();
          final result = await edit(playingId);
          if (playingItemId() != playingId) throw const _PlayingEntryChanged();
          return result;
        });
      } on _PlayingEntryChanged {
        continue;
      }
    }
  }

  /// Rebuilds the play order of [sessionId] around [currentItemId], for every
  /// queue: the played prefix (entries up to and including the current item)
  /// is kept as played, the future manual items come next, then the unplayed
  /// main items. Those are kept in their current order when preserving a
  /// shuffled future, else put in canonical order, or reshuffled with the
  /// injected generator when shuffle is on. Item ids are the identity, so a
  /// duplicated track is two items. [orderBefore] is the play order to start
  /// from, null: the stored one.
  Future<void> rebuildEffectiveOrder(
    int sessionId, {
    required int currentItemId,
    required bool preserveShuffledMainFuture,
    required bool isShuffleOn,
    List<int>? orderBefore,
  }) async {
    var entries = await _queueRepo.getPlaybackEntries(sessionId);
    if (entries.isEmpty) return;
    if (orderBefore != null) {
      final places = {for (final (i, id) in orderBefore.indexed) id: i};
      entries = entries.sortedBy(
        (entry) => places[entry.itemId] ?? places.length,
      );
    }

    final currentIndex = entries.indexWhere(
      (entry) => entry.itemId == currentItemId,
    );
    if (currentIndex < 0) return;

    final prefixIds = entries
        .take(currentIndex + 1)
        .map((entry) => entry.itemId)
        .toList(growable: false);
    final playedIds = prefixIds.toSet();
    final manualIds = await _queueRepo.getQueueTypeItemIds(
      sessionId,
      QueueItemTypes.manual,
    );
    final futureManualIds = manualIds
        .where((itemId) => !playedIds.contains(itemId))
        .toList(growable: false);

    final List<int> futureMainItemIds;
    if (preserveShuffledMainFuture) {
      futureMainItemIds = entries
          .skip(currentIndex + 1)
          .where(
            (entry) =>
                entry.queueType == QueueItemTypes.main &&
                !playedIds.contains(entry.itemId),
          )
          .map((entry) => entry.itemId)
          .toList(growable: false);
    } else {
      final canonicalMainIds = await _queueRepo.getCanonicalItemIds(sessionId);
      final unplayed = canonicalMainIds
          .where((itemId) => !playedIds.contains(itemId))
          .toList(growable: false);
      futureMainItemIds = isShuffleOn
          ? shuffleItems(unplayed, _random)
          : unplayed;
    }

    await _queueRepo.replacePlayOrder(sessionId, [
      ...prefixIds,
      ...futureManualIds,
      ...futureMainItemIds,
    ]);
  }
}

/// Rolls back an edit that was written around an entry that plays no more.
class _PlayingEntryChanged implements Exception {
  const _PlayingEntryChanged();
}
