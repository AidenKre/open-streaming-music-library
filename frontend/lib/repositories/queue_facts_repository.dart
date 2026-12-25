import 'package:frontend/database/database.dart';
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/queue_repository.dart';

/// How many tracks there are and how long they take: null when the length of
/// one is unknown.
typedef QueuedGroup = ({int count, double? seconds});

/// The tracks after an entry of a queue: those added by hand and those of its
/// source, each null when there are none.
typedef TracksToCome = ({QueuedGroup? added, QueuedGroup? source});

/// Which rows of a queue to read: from [before] places before the first of
/// [anchors] that is still in it to [after] places after that. A negative
/// [before] begins behind the anchor.
typedef StretchSpan = ({List<int> anchors, int before, int after});

/// The rows of a queue at the places from [start] to before [end], of [total].
typedef QueueStretch = ({
  List<QueueTrackEntry> entries,
  int start,
  int end,
  int total,
});

/// What the lists and the player show of a stored queue. Every read is live.
class QueueFactsRepository {
  QueueFactsRepository(AppDatabase db, QueueRepository queue);

  /// Null while [itemId] is not in the queue.
  Stream<TracksToCome?> watchTracksToCome(int sessionId, int itemId) =>
      throw UnimplementedError();

  /// Null while there is no such queue.
  Stream<QueueOrigin?> watchOrigin(int sessionId) => throw UnimplementedError();

  /// The track that Next plays when [itemId] is the current entry; null when
  /// nothing follows. With [playsOffline] it is the next one that passes.
  Stream<TrackUI?> watchNextTrack(
    int sessionId,
    int itemId, {
    required QueueRepeatMode repeat,
    bool Function(TrackUI track)? playsOffline,
  }) => throw UnimplementedError();

  /// The rows that [span] asks for at the time of each read; null while none of
  /// its anchors is in the queue.
  Stream<QueueStretch?> watchStretch(
    int sessionId,
    StretchSpan Function() span,
  ) => throw UnimplementedError();
}
