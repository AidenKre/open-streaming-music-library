// Picked files that the library already has are never sent, so they are no
// import for the library sync.
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_import_sync.dart';
import 'package:frontend/services/uploads/upload_manager.dart'
    show uploadIntentStoreProvider;

import '../../helpers/fake_clock.dart';
import '../../helpers/forwarding_intent_store.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_intent_record.dart' show newIntent, seedUploadRun;

void main() {
  _syncTests();
  _countTests();
}

void _syncTests() {
  test('files the library had when they were picked start no sync, and the '
      'first import after them starts its own at once', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db, reconciled: true);
    final clock = FakeClock();
    final store = ForwardingIntentStore(
      db: db,
      binding: ServerBindingRepository(db),
      clock: clock,
    );
    await seedUploadRun(
      db,
      runId: 'r-1',
      bindingToken: token,
      state: 'sending',
    );
    var syncs = 0;
    final synced = Completer<void>();
    final container = testContainer(
      db: db,
      clock: clock,
      overrides: [
        uploadIntentStoreProvider.overrideWithValue(store),
        uploadLibrarySyncProvider.overrideWithValue(() async {
          syncs++;
          if (!synced.isCompleted) synced.complete();
          return true;
        }),
      ],
      disposeAtEnd: false,
    );
    final sync = container.read(uploadImportSyncProvider);
    addTearDown(() async {
      container.dispose();
      await sync.close();
    });
    await store.delivers({});

    await store.insertAll(token, [
      for (final i in [0, 1, 2]) newIntent('known-$i', index: i, runId: 'r-1'),
    ], state: .duplicate);
    await store.insertAll(token, [
      newIntent('new', batch: 'b-2', runId: 'r-1'),
    ], state: .allocated);
    await store.deliversWhere(
      (counts) => counts[UploadItemState.allocated] == 1,
    );
    expect((syncs, sync.owed), (0, false));

    // No time has passed on the clock, so a sync before this one would hold it
    // back for a minute.
    await store.update(token, ['new'], lastState: const Value('imported'));
    await store.deliversWhere(
      (counts) => counts[UploadItemState.imported] == 1,
    );
    await synced.future;
    expect(syncs, 1);
  });
}

void _countTests() {
  test('a file that was sent and one of a ZIP count as duplicates that '
      'arrived, a picked file that was never sent does not', () async {
    final db = testDatabase();
    final token = await seedTestBinding(db, reconciled: true);
    final store = ForwardingIntentStore(
      db: db,
      binding: ServerBindingRepository(db),
      clock: FakeClock(),
    );
    await seedUploadRun(db, runId: 'r-1', bindingToken: token, state: 'done');
    await store.insertAll(token, [
      for (final i in [0, 1, 2]) newIntent('known-$i', index: i, runId: 'r-1'),
      newIntent('sent', index: 3, runId: 'r-1'),
      newIntent('of-a-zip', batch: 'b-2'),
    ], state: .duplicate);
    await store.update(token, [
      'sent',
    ], transferOperationUuid: const Value('op'));

    expect(await store.watchStateCounts(token).first, {
      UploadItemState.duplicate: 2,
    });
  });
}
