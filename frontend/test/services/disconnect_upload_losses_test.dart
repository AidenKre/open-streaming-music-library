// Disconnect wipes what only this device holds of its uploads, so its
// confirmation names that as Log out does.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/uploads/upload_manager.dart';

import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';
import '../helpers/upload_intent_record.dart' show newIntent;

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
    final app = testContainer(db: db, offline: true);
    final store = app.read(uploadIntentStoreProvider);
    var n = 0;
    Future<String> upload(UploadItemState state, {String? draft}) async {
      final item = 'u-${++n}';
      await store.insertAll(token, [newIntent(item, index: n)], state: state);
      if (draft != null) {
        await store.update(token, [item], draftJson: Value(draft));
      }
      return item;
    }

    await upload(.reviewReady, draft: _typed);
    await upload(.duplicateConflict, draft: _typed);
    await upload(.reviewReady, draft: _untouched);
    for (var i = 0; i < 3; i++) {
      await upload(.reviewSubmitted);
    }
    for (var i = 0; i < 4; i++) {
      await upload(.cancelling);
    }
    final reset = app.read(localResetServiceProvider);
    const held = [
      'Tags typed for 2 uploads',
      '3 uploads confirmed in Review, not yet answered',
      '4 uploads being cancelled',
    ];

    expect(await reset.pendingLossSummaries(), held);

    await upload(.allocated);
    expect(await reset.pendingLossSummaries(), [
      '1 upload not yet sent',
      ...held,
    ]);
  });
}
