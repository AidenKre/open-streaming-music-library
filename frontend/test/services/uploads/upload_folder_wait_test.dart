// A run that waits for its folder sends nothing until the pick, and its files
// do not take the place of files that can be sent.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart';

void main() {
  _waitingForFolderTests();
}

void _waitingForFolderTests() {
  group('a run waiting for its folder', () {
    late AppDatabase db;
    late String token;
    late UploadRunStore runs;
    late UploadIntentStore intents;

    setUp(() async {
      db = testDatabase();
      final binding = ServerBindingRepository(db);
      final clock = FakeClock(startUtcMs: 5000);
      token = await seedTestBinding(db, reconciled: true);
      runs = UploadRunStore(db: db, binding: binding, clock: clock);
      intents = UploadIntentStore(db: db, binding: binding, clock: clock);
      for (final (id, owner, state) in [
        ('run-waits', token, UploadRunState.needsFolder),
        ('run-sends', token, UploadRunState.sending),
        ('run-elsewhere', 'another-sign-in', UploadRunState.needsFolder),
      ]) {
        await seedUploadRun(db, runId: id, bindingToken: owner, state: state);
      }
    });

    test('is the only run named as waiting, of this sign-in alone', () async {
      expect(await runs.waitingForFolder(token), {'run-waits'});
    });

    test('has none of its files counted or read as waiting to be sent, '
        'and holds back no other file', () async {
      const runOf = ['run-waits', 'run-sends', null, 'run-waits'];
      await intents.insertAll(token, [
        for (var i = 0; i < runOf.length; i++)
          newIntent('i-$i', index: i, runId: runOf[i]),
      ], state: .allocating);

      expect(await intents.countInStates(token, {.allocating}), 2);
      final oldest = await intents.oldestWaiting(token, limit: 2);
      expect([for (final i in oldest) i.itemUuid], ['i-1', 'i-2']);
    });
  });
}
