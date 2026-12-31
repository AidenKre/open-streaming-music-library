// The warnings of what a disconnect or a sign-out would lose, with counts of
// 1,000 and more.
import 'package:drift/drift.dart' show Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/logout_losses.dart';

import '../helpers/seed_intents.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

const _count = 1200;
const _numbers =
    'WITH RECURSIVE seq(k) AS (SELECT 1 UNION ALL SELECT k + 1 FROM seq '
    'WHERE k < $_count)';

void _disconnectTests() {
  test('a disconnect writes every count it warns about with a comma', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db);
    await db.customStatement(
      'INSERT INTO pending_edits (uuid_id, values_json, write_mode, status, '
      "updated_at) $_numbers SELECT 'u' || k, '{}', 'db_only', 'pending', 1 "
      'FROM seq',
    );
    await db.customStatement(
      'INSERT INTO history_events (event_uuid, kind, entity_type, entity_ref, '
      "occurred_at, pending_upload) $_numbers SELECT 'e' || k, 'play', "
      "'track', 'u', 1, 1 FROM seq",
    );
    await seedIntentSequence(
      db,
      _count,
      projection:
          "'i' || k, 'batch', k, 'name', 'allocated', ?2, 1, 1, NULL, NULL, "
          "'digest', 1",
      variables: [Variable.withString(token)],
    );
    final targets = [
      for (var i = 0; i < _count; i++) '{"uuid_id":"u$i","base_revision":1}',
    ];
    await db.customStatement(
      'INSERT INTO durable_submissions (operation_uuid, kind, '
      'local_binding_id, frozen_body_json, state, created_at, updated_at) '
      "VALUES ('op', 'track_deletion', ?, ?, 'prepared', 1, 1)",
      [token, '{"targets":[${targets.join(',')}],"confirmed_count":$_count}'],
    );

    final app = testContainer(db: db, offline: true);
    expect(
      [
        for (final reporter in app.read(lossReportersProvider))
          await reporter.pendingLossSummary(),
      ],
      [
        '1,200 unsent metadata edits',
        '1,200 unsent history events',
        '1,200 uploads not yet sent',
        '1,200 deletions not yet confirmed',
      ],
    );
  });
}

void _signOutTests() {
  test('a sign-out writes every count it warns about with a comma, and one as '
      'one', () {
    LogoutLosses losses(int count) => LogoutLosses(
      unsentUploads: count,
      reviewDrafts: count,
      unsentReviews: count,
      unsentCancels: count,
      unsentDeletions: count,
      unconfirmedDeletions: count,
    );
    expect(losses(_count).lines, [
      "1,200 uploads that didn't finish",
      'Tags typed for 1,200 uploads',
      '1,200 uploads confirmed in Review, not yet answered',
      '1,200 uploads being cancelled',
      '1,200 track deletions',
      "1,200 track deletions the server hasn't confirmed",
    ]);
    expect(losses(1).lines, [
      "1 upload that didn't finish",
      'Tags typed for 1 upload',
      '1 upload confirmed in Review, not yet answered',
      '1 upload being cancelled',
      '1 track deletion',
      "1 track deletion the server hasn't confirmed",
    ]);
  });
}

void main() {
  _disconnectTests();
  _signOutTests();
}
