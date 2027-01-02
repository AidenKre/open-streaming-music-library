import 'package:drift/drift.dart' show Variable;
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/repositories/queue_track_removal.dart';

/// The track `u<itemId>` as an engine is handed it, at the place [itemId].
QueuePlaybackEntry playbackEntry(int itemId, {String? filePath}) =>
    QueuePlaybackEntry(
      itemId: itemId,
      queueType: QueueItemTypes.main,
      canonicalPosition: itemId,
      playPosition: itemId,
      uuidId: 'u$itemId',
      filePath: filePath,
    );

extension StoredQueue on QueueRepository {
  Future<List<QueueTrackEntry>> tracksInPlayOrder(int sessionId) async =>
      getSessionTracksPage(
        sessionId,
        startPlayPosition: 0,
        limit: (await getOrder(sessionId)).length,
      );

  Future<List<int>> itemIdsInPlayOrder(int sessionId) async => [
    for (final entry in await getOrder(sessionId)) entry.itemId,
  ];

  /// Takes the tracks [uuids] out of every queue as a sync does: inside a
  /// fenced transaction. They stay in the library.
  Future<QueueTrackRemovalResult> removeTracksAsSyncDoes(List<String> uuids) =>
      writeAtomically(() => removeTrackUuidsFromQueuesInTransaction(uuids));
}

/// How many play-order rows [sessionId] holds, counted straight from the
/// table with the session id bound.
Future<int> playOrderCount(AppDatabase db, int sessionId) async {
  final row = await db
      .customSelect(
        'SELECT COUNT(*) AS c FROM queue_session_play_order '
        'WHERE session_id = ?',
        variables: [Variable.withInt(sessionId)],
      )
      .getSingle();
  return row.read<int>('c');
}

/// Makes [db] refuse to delete the queue entry [itemId], until
/// [allowQueueRemovals].
Future<void> refuseQueueRemoval(AppDatabase db, int itemId) =>
    db.customStatement(
      'CREATE TRIGGER refuse_removal BEFORE DELETE ON queue_session_items '
      "WHEN OLD.item_id = $itemId BEGIN SELECT RAISE(ABORT, 'refused'); END",
    );

Future<void> allowQueueRemovals(AppDatabase db) =>
    db.customStatement('DROP TRIGGER refuse_removal');

/// Counts from now on what [db] rewrites of the places of queue entries.
Future<PlaceWrites> watchPlaceWrites(AppDatabase db) async {
  await db.customStatement(
    'CREATE TEMP TABLE place_writes (item_id INTEGER, place INTEGER)',
  );
  for (final (table, column) in const [
    ('queue_session_play_order', 'play_position'),
    ('queue_session_items', 'position'),
  ]) {
    await db.customStatement(
      'CREATE TEMP TRIGGER log_$table AFTER UPDATE OF $column ON main.$table '
      'BEGIN INSERT INTO place_writes VALUES (NEW.item_id, NEW.$column); END',
    );
  }
  return PlaceWrites._(db);
}

class PlaceWrites {
  PlaceWrites._(this._db);
  final AppDatabase _db;

  /// The entries rewritten since the last call, whatever was written to them.
  Future<Set<int>> takeEntries() async {
    final rows = await _db
        .customSelect('SELECT DISTINCT item_id FROM place_writes')
        .get();
    await _db.customStatement('DELETE FROM place_writes');
    return {for (final row in rows) row.read<int>('item_id')};
  }

  /// The most often that one entry was given a new place in play order or
  /// among its kind. A place below zero only makes room and is not counted.
  Future<int> mostPerEntry() async {
    final row = await _db
        .customSelect(
          'SELECT COALESCE(MAX(n), 0) AS most FROM (SELECT COUNT(*) AS n '
          'FROM place_writes WHERE place >= 0 GROUP BY item_id)',
        )
        .getSingle();
    return row.read<int>('most');
  }
}
