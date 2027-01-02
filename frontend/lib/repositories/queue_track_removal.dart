/// What removing tracks did to the queues that held them.
class QueueTrackRemovalResult {
  final Set<int> affectedSessionIds;

  /// Sessions whose current item was removed at the end of the queue with
  /// no wrap (repeat off or one): their current item now rests on the last
  /// survivor, and playback there must stop rather than go on.
  final Set<int> endedSessionIds;

  /// Every session whose removed current item got a landing decision in
  /// this call (ended or not): the latest verdict on [endedSessionIds] for
  /// these replaces any earlier one.
  final Set<int> relandedSessionIds;

  const QueueTrackRemovalResult({
    required this.affectedSessionIds,
    this.endedSessionIds = const {},
    this.relandedSessionIds = const {},
  });
}

/// On which side of a removed current entry the one that took its place stood.
/// The places do not tell: they are closed up after a removal.
class LandingSides {
  final _before = <int>{};

  /// Notes the entry that each session of [landings] landed on, null for none.
  /// Those of [endedSessionIds] had nothing left behind the removed entry.
  void note(Map<int, int?> landings, {required Set<int> endedSessionIds}) {
    for (final MapEntry(key: sessionId, value: landing) in landings.entries) {
      if (landing == null) continue;
      endedSessionIds.contains(sessionId)
          ? _before.add(landing)
          : _before.remove(landing);
    }
  }

  /// Whether the entry [itemId] took the place of a removed one after it.
  bool isBeforeRemoved(int? itemId) => _before.contains(itemId);
}
