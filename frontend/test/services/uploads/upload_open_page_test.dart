// What the reads behind an open page tell it: a write that changes nothing it
// shows sends nothing again, and the clean-up of old records does.
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart' hide UploadRun;
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart' show newIntent, seedUploadRun;

void main() {
  _openPageTests();
}

void _openPageTests() {
  group('what an open page hears', () {
    late AppDatabase db;
    late UploadIntentStore store;
    late String token;

    setUp(() async {
      db = testDatabase();
      token = await seedTestBinding(db, reconciled: true);
      store = UploadIntentStore(
        db: db,
        binding: ServerBindingRepository(db),
        clock: FakeClock(startUtcMs: 1000),
      );
    });

    testWidgets('a write to another upload sends the rows of an open review '
        'no second time, however many uploads it spans', (tester) async {
      await store.insertAll(token, [
        newIntent('a', batch: 'k-0'),
        newIntent('z', batch: 'elsewhere'),
      ], state: .allocating);
      final one = <List<UploadIntentRecord>>[];
      final many = <List<UploadIntentRecord>>[];
      final subs = [
        store.watchBatches(token, ['k-0']).listen(one.add),
        store
            .watchBatches(token, [for (var n = 0; n <= 500; n++) 'k-$n'])
            .listen(many.add),
      ];
      await tester.pump();
      await tester.pump(UploadIntentStore.countGap);

      await store.update(token, ['z'], lastState: const Value('allocated'));
      await tester.pump();
      await tester.pump(UploadIntentStore.countGap);

      expect([one.length, many.length], [1, 1]);
      for (final sub in subs) {
        unawaited(sub.cancel());
      }
      await tester.pump();
    });

    test(
      'an unpacked archive and a run that are cleaned up leave it',
      () async {
        await store.insertAll(token, [newIntent('zip')], state: .expanded);
        await seedUploadRun(
          db,
          runId: 'old-run',
          bindingToken: token,
          state: 'done',
          filesPrepared: 1,
        );
        final rows = StreamIterator(
          store.watchPage(token, offset: 0, limit: 10),
        );
        final runs = StreamIterator(
          UploadRunStore(
            db: db,
            binding: ServerBindingRepository(db),
            clock: FakeClock(startUtcMs: 1000),
          ).watchForBinding(token),
        );
        addTearDown(rows.cancel);
        addTearDown(runs.cancel);
        await rows.moveNext();
        await runs.moveNext();
        expect((rows.current.length, runs.current.length), (1, 1));

        await store.pruneEnded(token, updatedBeforeMs: 1 << 50);

        await rows.moveNext();
        await runs.moveNext();
        expect(rows.current, isEmpty);
        expect(runs.current, isEmpty);
      },
      timeout: const Timeout(Duration(seconds: 5)),
    );
  });
}
