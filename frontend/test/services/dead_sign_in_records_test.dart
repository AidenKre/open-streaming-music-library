// The upload and deletion records a log-out kept are taken over by the same
// user's next login. Every kept sign-in token is remembered, so a log-out
// moves no rows: no failed move there can leave the kept records under a
// token the next take-over deletes as a leftover.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/dead_sign_in_records.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';

void main() {
  late AppDatabase db;
  late ServerBindingRepository binding;

  setUp(() {
    db = testDatabase();
    binding = ServerBindingRepository(db);
  });

  Future<void> intent(String uuid, String token) => db.customStatement(
        'INSERT INTO upload_intents (item_uuid, batch_uuid, '
        'selection_index, display_name, expected_sha256, last_state, '
        'draft_json, local_binding_id, created_at, updated_at) VALUES '
        "(?, 'b-1', 0, 'a.flac', 'abc', 'transferring', "
        "'{\"v\":1}', ?, 1, 1)",
        [uuid, token],
      );

  Future<void> submission(String op, String token) => db.customStatement(
        'INSERT INTO durable_submissions (operation_uuid, kind, '
        'local_binding_id, frozen_body_json, state, created_at, '
        "updated_at) VALUES (?, 'upload_allocation', ?, '{}', 'prepared', "
        '1, 1)',
        [op, token],
      );

  Future<void> run(String id, String token) => db.customStatement(
        'INSERT INTO upload_runs (run_id, local_binding_id, kind, label, '
        "auto_import, state, created_at, updated_at) VALUES (?, ?, 'folder', "
        "'Music', 0, 'sending', 1, 1)",
        [id, token],
      );

  Future<void> digest(String path, String token) => db.customStatement(
        'INSERT INTO upload_digest_cache (local_binding_id, source_path, '
        'byte_length, mtime_ms, sha256, hashed_at) '
        "VALUES (?, ?, 3, 1000, 'ab', 1)",
        [token, path],
      );

  Future<void> recordsOf(String token) async {
    await digest('/m/$token.flac', token);
    await intent('i-$token', token);
    await submission('op-$token', token);
    await run('r-$token', token);
  }

  Future<List<String>> tokensIn(String table) async => [
        for (final r in await db
            .customSelect(
                'SELECT local_binding_id AS t FROM $table ORDER BY rowid')
            .get())
          r.read<String>('t'),
      ];

  // The database refuses to move a row to another token, as a busy database
  // would at log-out.
  Future<void> refuseMoves() async {
    for (final table in DeadSignInRecords.tables) {
      await db.customStatement(
        'CREATE TRIGGER refuse_move_$table BEFORE UPDATE OF local_binding_id '
        "ON $table BEGIN SELECT RAISE(ABORT, 'database is busy'); END",
      );
    }
  }

  Future<void> allowMoves() async {
    for (final table in DeadSignInRecords.tables) {
      await db.customStatement('DROP TRIGGER refuse_move_$table');
    }
  }

  Future<void> keepThenTakeOver(Map<String, Object> kept) async {
    SharedPreferences.setMockInitialValues(kept);
    final current = await seedTestBinding(db);
    await recordsOf('K1');
    await recordsOf(current);
    await recordsOf('discarded');
    final records = DeadSignInRecords(db: db, binding: binding);

    await refuseMoves();
    // The log-out only logs a failure to keep, and goes on.
    Object? keepError;
    await records.keepForNextLogin(current).catchError((Object e) {
      keepError = e;
    });
    await allowMoves();
    await binding.rotate();
    final next = (await binding.current())!.localBindingId;
    await records.takeOver(next);

    for (final table in DeadSignInRecords.tables) {
      expect(await tokensIn(table), [next, next],
          reason: '$table: the records of both kept sign-ins are taken over, '
              'the discarded ones removed');
    }
    expect(keepError, isNull, reason: 'a log-out moves no rows');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getKeys(), isEmpty, reason: 'nothing is kept any more');
  }

  test('the records of an earlier kept sign-in and of the one logging out '
      'are both taken over, though no row could move at log-out', () async {
    await keepThenTakeOver({
      'keptSignInTokens': ['K1'],
    });
  });

  test('a token kept under the earlier single preference is taken over too',
      () async {
    await keepThenTakeOver({'keptSignInToken': 'K1'});
  });

  test('two kept sign-ins that remembered the same path leave one row, and '
      'the take-over succeeds', () async {
    SharedPreferences.setMockInitialValues({
      'keptSignInTokens': ['K1'],
    });
    final current = await seedTestBinding(db);
    await digest('/m/same.flac', 'K1');
    await digest('/m/same.flac', current);
    final records = DeadSignInRecords(db: db, binding: binding);
    await records.keepForNextLogin(current);
    await binding.rotate();
    final next = (await binding.current())!.localBindingId;

    await records.takeOver(next);

    final rows = await db
        .customSelect('SELECT local_binding_id AS t, source_path AS p '
            'FROM upload_digest_cache')
        .get();
    expect([for (final r in rows) (r.read<String>('t'), r.read<String>('p'))],
        [(next, '/m/same.flac')]);
  });
}
