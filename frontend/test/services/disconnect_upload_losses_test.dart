// Disconnect wipes what only this device holds of its uploads, so its
// confirmation names that as Log out does.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/services/local_reset_service.dart';

import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

const _typed = '{"v":1,"edits":{"title":"Typed"}}';
const _untouched = '{"v":1,"edits":{}}';

void main() {
  _disconnectTests();
}

void _disconnectTests() {
  test('typed tags, unanswered reviews and cancels are named, though no file '
      'is left to send; one that is left is named before them', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db);
    var n = 0;
    Future<void> upload(String state, {String? draft}) => db.customStatement(
      'INSERT INTO upload_intents (item_uuid, batch_uuid, selection_index, '
      'display_name, expected_sha256, last_state, draft_json, '
      'local_binding_id, created_at, updated_at) '
      "VALUES (?, 'b', ?, 'a.flac', 'abc', ?, ?, ?, 1, 1)",
      ['u-${++n}', n, state, draft, token],
    );
    await upload('review_ready', draft: _typed);
    await upload('duplicate_conflict', draft: _typed);
    await upload('review_ready', draft: _untouched);
    for (var i = 0; i < 3; i++) {
      await upload('review_submitted');
    }
    for (var i = 0; i < 4; i++) {
      await upload('cancelling');
    }
    final app = testContainer(db: db, offline: true);
    final reset = app.read(localResetServiceProvider);
    const held = [
      'Tags typed for 2 uploads',
      '3 uploads confirmed in Review, not yet answered',
      '4 uploads being cancelled',
    ];

    expect(await reset.pendingLossSummaries(), held);

    await upload('allocated');
    expect(await reset.pendingLossSummaries(), [
      '1 upload not yet sent',
      ...held,
    ]);
  });
}
