import 'package:drift/drift.dart' show Variable;
import 'package:frontend/database/database.dart';

/// Inserts [count] upload intents in one statement: a recursive CTE yields
/// `k = 0 … count - 1` (no row for a count of zero) and [projection] turns
/// each `k` into the row's values.
///
/// [projection] is SQL written by the test fixture that calls this, never a
/// value from elsewhere. It gives, in this order: item, batch, selection
/// index, display name, state, binding, created time, updated time, run,
/// parent, digest and length; every other column keeps its default. [count]
/// is bound as `?1`, so the projection refers to its own [variables] as `?2`
/// onward, in the order given.
Future<void> seedIntentSequence(
  AppDatabase db,
  int count, {
  required String projection,
  required List<Variable> variables,
}) => db.customUpdate(
  'WITH RECURSIVE seq(k) AS ('
  'SELECT 0 UNION ALL SELECT k + 1 FROM seq WHERE k + 1 < ?1) '
  'INSERT INTO upload_intents (item_uuid, batch_uuid, selection_index, '
  'display_name, last_state, local_binding_id, created_at, updated_at, '
  'run_id, parent_item_uuid, expected_sha256, expected_length) '
  'SELECT $projection FROM seq WHERE k < ?1',
  variables: [Variable<int>(count), ...variables],
  updates: {db.uploadIntents},
);
