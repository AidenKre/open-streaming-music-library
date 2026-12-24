import 'package:drift/drift.dart' show Variable;
import 'package:frontend/database/database.dart';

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
