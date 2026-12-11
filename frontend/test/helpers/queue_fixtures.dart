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
