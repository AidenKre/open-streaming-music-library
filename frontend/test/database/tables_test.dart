// The upload intents' state index serves the oldest-waiting read in its own
// order, so a pass over a folder of tens of thousands of waiting files reads
// only the rows it takes and never sorts all of them.

import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';

import '../helpers/fake_clock.dart';
import '../helpers/query_probes.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import '../helpers/upload_intent_record.dart' show newIntent, seedUploadRun;

void main() {
  late AppDatabase db;
  late SelectRecorder recorder;
  late UploadIntentStore store;
  late String token;
  late ServerBindingRepository binding;

  setUp(() async {
    recorder = SelectRecorder(capture: true);
    db = testDatabase(interceptor: recorder);
    token = await seedTestBinding(db, reconciled: true);
    binding = ServerBindingRepository(db);
    store = UploadIntentStore(
      db: db,
      binding: binding,
      clock: FakeClock(startUtcMs: 7000),
    );
  });

  test('the oldest-waiting read needs no sort of the waiting rows: the state '
      'index holds them in the display order', () async {
    await store.insertAll(token, [
      for (var i = 0; i < 3; i++) newIntent('i-$i', index: i),
    ], state: UploadIntentState.allocating);

    recorder.reset();
    await store.oldestWaiting(token, limit: 2);
    final reads = [
      for (final s in recorder.statements)
        if (s.sql.contains('upload_intents')) s,
    ];
    expect(reads, hasLength(1));

    final plan = await db
        .customSelect(
          'EXPLAIN QUERY PLAN ${reads.single.sql}',
          variables: [for (final a in reads.single.args) Variable(a)],
        )
        .get();
    final details = [for (final r in plan) r.read<String>('detail')];
    expect(
      details.any((d) => d.contains('idx_upload_intents_state')),
      isTrue,
      reason: 'read through the state index:\n$details',
    );
    expect(
      details.where((d) => d.contains('USE TEMP B-TREE FOR ORDER BY')),
      isEmpty,
      reason: 'the index gives the order, so nothing is sorted:\n$details',
    );
  });

  test("the oldest-waiting read of the allocation pass, with its runs "
      'subquery, needs no sort either and returns the oldest rows of no '
      'excluded run', () async {
    await seedUploadRun(
      db,
      runId: 'run-folder',
      bindingToken: token,
      state: UploadRunState.needsFolder,
    );
    await seedUploadRun(
      db,
      runId: 'run-sending',
      bindingToken: token,
      state: UploadRunState.sending,
    );
    const runs = [
      'run-folder',
      'run-sending',
      null,
      'run-folder',
      'run-sending',
    ];
    await store.insertAll(token, [
      for (var i = 0; i < runs.length; i++)
        newIntent('i-$i', index: i, runId: runs[i]),
    ], state: UploadIntentState.allocating);

    recorder.reset();
    final rows = await store.oldestWaiting(
      token,
      limit: 2,
      excludeRunsInState: UploadRunState.needsFolder,
    );
    final reads = [
      for (final s in recorder.statements)
        if (s.sql.contains('upload_intents')) s,
    ];
    expect(reads, hasLength(1));
    expect(reads.single.sql, contains('upload_runs'));

    final plan = await db
        .customSelect(
          'EXPLAIN QUERY PLAN ${reads.single.sql}',
          variables: [for (final a in reads.single.args) Variable(a)],
        )
        .get();
    final details = [for (final r in plan) r.read<String>('detail')];
    expect(
      details.any((d) => d.contains('idx_upload_intents_state')),
      isTrue,
      reason: 'read through the state index:\n$details',
    );
    expect(
      details.where((d) => d.contains('USE TEMP B-TREE FOR ORDER BY')),
      isEmpty,
      reason: 'the index gives the order, so nothing is sorted:\n$details',
    );
    expect([for (final r in rows) r.itemUuid], ['i-1', 'i-2']);
  });

  test('the grouped top-level count reads the index alone, never the rows of '
      'the table', () async {
    await store.insertAll(token, [
      for (var i = 0; i < 3; i++) newIntent('i-$i', index: i),
    ], state: UploadIntentState.allocating);

    recorder.reset();
    await store.watchTopLevelCounts(token).first;
    final reads = [
      for (final s in recorder.statements)
        if (s.sql.contains('upload_intents')) s,
    ];
    expect(reads, hasLength(1));

    final plan = await db
        .customSelect(
          'EXPLAIN QUERY PLAN ${reads.single.sql}',
          variables: [for (final a in reads.single.args) Variable(a)],
        )
        .get();
    final details = [for (final r in plan) r.read<String>('detail')];
    expect(
      details.any((d) => d.contains('COVERING INDEX')),
      isTrue,
      reason: 'counted from an index alone:\n$details',
    );
    expect(
      details.where((d) => d.startsWith('SCAN upload_intents')),
      isEmpty,
      reason: 'no scan of the intents:\n$details',
    );
  });

  test("the list's row count is the sum of the grouped counts, after inserts "
      'and deletes', () async {
    final reads = UploadsListReads(store, binding);
    Future<void> put(
      String item, {
      String? parent,
      String state = 'imported',
    }) => db
        .into(db.uploadIntents)
        .insert(
          UploadIntentsCompanion.insert(
            itemUuid: item,
            batchUuid: 'b-1',
            selectionIndex: 0,
            displayName: '$item.flac',
            lastState: state,
            localBindingId: token,
            createdAt: 1,
            updatedAt: 1,
            parentItemUuid: Value(parent),
          ),
        );
    Future<int> grouped() async =>
        (await store.watchTopLevelCounts(token).first).values.fold<int>(
          0,
          (a, b) => a + b,
        );

    final counts = reads.watchRowCount().asBroadcastStream();
    expect(await counts.first, 0);

    await put('zip', state: 'expanded');
    await put('child', parent: 'zip', state: 'review_ready');
    await put('a');
    await put('b', state: 'failed');
    await counts.firstWhere((n) => n == 3);
    expect(await grouped(), 3);

    await db.customUpdate(
      "DELETE FROM upload_intents WHERE item_uuid IN ('a', 'zip')",
      updates: {db.uploadIntents},
    );
    await counts.firstWhere((n) => n == 1);
    expect(await grouped(), 1);
  });
}
