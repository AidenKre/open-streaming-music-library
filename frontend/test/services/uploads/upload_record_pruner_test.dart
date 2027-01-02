// Pruning ended uploads: the intents of uploads that ended more than 30 days
// ago go, with the request records of their allocation, transfer and review
// operations and their run once it is final and empty. An unfinished item is
// never taken, at any age. Rows are written and read through raw SQL,
// independently of the stores' own read paths.
import 'dart:async';

import 'package:drift/drift.dart' show QueryExecutor, QueryInterceptor;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_digest_cache.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_record_pruner.dart';

import '../../helpers/delete_jobs_harness.dart' show DeleteJobsHarness;
import '../../helpers/fake_clock.dart';
import '../../helpers/query_probes.dart' show RowCounter;
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_manager_harness.dart';

const _dayMs = 24 * 60 * 60 * 1000;
const _nowMs = 100 * _dayMs;
const _otherBinding = 'other-binding';

void main() {
  _cleanStartTests();
  late AppDatabase db;
  late ServerBindingRepository binding;
  late UploadIntentStore intents;
  late DurableSubmission submissions;
  late UploadRecordPruner pruner;
  late String token;
  Set<String>? unfinishedJobs;

  setUp(() async {
    db = testDatabase();
    binding = ServerBindingRepository(db);
    final clock = FakeClock(startUtcMs: _nowMs);
    token = await seedTestBinding(db, reconciled: true);
    unfinishedJobs = <String>{};
    intents = UploadIntentStore(db: db, binding: binding, clock: clock);
    submissions = DurableSubmission(db: db, binding: binding, clock: clock);
    pruner = UploadRecordPruner(
      intents: intents,
      submissions: submissions,
      unfinishedDeletionJobs: () async => unfinishedJobs,
      now: () => DateTime.fromMillisecondsSinceEpoch(_nowMs, isUtc: true),
      digestCache: UploadDigestCacheStore(
        db: db,
        binding: binding,
        clock: clock,
      ),
    );
  });

  int daysAgo(int days) => _nowMs - days * _dayMs;

  Future<void> intent(
    String item, {
    required String state,
    required int updatedAt,
    String batch = 'batch-1',
    String? run = 'run-1',
    String? operation,
    String? transfer,
    String? bindingId,
  }) => db.customStatement(
    'INSERT INTO upload_intents (item_uuid, batch_uuid, selection_index, '
    'display_name, last_state, operation_uuid, transfer_operation_uuid, '
    'local_binding_id, created_at, updated_at, run_id) '
    'VALUES (?, ?, 0, ?, ?, ?, ?, ?, ?, ?, ?)',
    [
      item,
      batch,
      '$item.flac',
      state,
      operation,
      transfer,
      bindingId ?? token,
      updatedAt,
      updatedAt,
      run,
    ],
  );

  Future<void> run(
    String runId, {
    required String state,
    int? updatedAt,
    String? bindingId,
  }) => db.customStatement(
    'INSERT INTO upload_runs (run_id, local_binding_id, kind, label, '
    'auto_import, state, created_at, updated_at) '
    "VALUES (?, ?, 'files', 'Selected files', 0, ?, ?, ?)",
    [
      runId,
      bindingId ?? token,
      state,
      updatedAt ?? daysAgo(40),
      updatedAt ?? daysAgo(40),
    ],
  );

  Future<void> record(
    String operation,
    String kind, {
    required int updatedAt,
    String? bindingId,
  }) => db.customStatement(
    'INSERT INTO durable_submissions (operation_uuid, kind, '
    "local_binding_id, state, created_at, updated_at, end_dealt_with) "
    "VALUES (?, ?, ?, 'accepted', ?, ?, 1)",
    [operation, kind, bindingId ?? token, updatedAt, updatedAt],
  );

  Future<List<String>> ids(String table, String column) async => [
    for (final r
        in await db
            .customSelect('SELECT $column AS id FROM $table ORDER BY $column')
            .get())
      r.read<String>('id'),
  ];

  /// An imported file of [batch] with its three request records.
  Future<void> importedWithRecords(
    String item, {
    required int updatedAt,
    String batch = 'batch-1',
    String? run = 'run-1',
  }) async {
    await intent(
      item,
      state: 'imported',
      updatedAt: updatedAt,
      batch: batch,
      run: run,
      operation: 'review-$item',
      transfer: 'transfer-$item',
    );
    await record(batch, 'upload_allocation', updatedAt: updatedAt);
    await record('transfer-$item', 'upload_content', updatedAt: updatedAt);
    await record('review-$item', 'upload_commit', updatedAt: updatedAt);
  }

  test(
    'an imported upload updated 31 days ago is pruned with its '
    'allocation, transfer and review records and its done, empty run',
    () async {
      await run('run-1', state: UploadRunState.done);
      await importedWithRecords('item-1', updatedAt: daysAgo(31));

      await pruner.runOnce(token);

      expect(await ids('upload_intents', 'item_uuid'), isEmpty);
      expect(await ids('durable_submissions', 'operation_uuid'), isEmpty);
      expect(await ids('upload_runs', 'run_id'), isEmpty);
    },
  );

  test('an imported upload updated 29 days ago is kept, with its records '
      'and its run', () async {
    await run('run-1', state: UploadRunState.done);
    await importedWithRecords('item-1', updatedAt: daysAgo(29));

    await pruner.runOnce(token);

    expect(await ids('upload_intents', 'item_uuid'), ['item-1']);
    expect(await ids('durable_submissions', 'operation_uuid'), [
      'batch-1',
      'review-item-1',
      'transfer-item-1',
    ]);
    expect(await ids('upload_runs', 'run_id'), ['run-1']);
  });

  test('a review_ready upload is kept at any age, and so is every state '
      'that is not ended, failed or rejected', () async {
    final kept = [
      'review_ready',
      'duplicate_conflict',
      'allocated',
      'receiving',
      'validating',
      'committing',
      'allocating',
      'transferring',
      'source_changed',
      'needs_reselect',
      'cancelling',
      'review_submitted',
      'on_other_device',
    ];
    for (final state in kept) {
      await intent('item-$state', state: state, updatedAt: daysAgo(400));
    }
    final ended = [
      ...UploadStateGroup.ended.states.wireNames,
      'failed',
      'rejected',
      // An unpacked ZIP with no file of it left.
      'expanded',
    ];
    for (final state in ended) {
      await intent('item-$state', state: state, updatedAt: daysAgo(400));
    }

    await pruner.runOnce(token);

    expect(
      await ids('upload_intents', 'item_uuid'),
      unorderedEquals([for (final s in kept) 'item-$s']),
    );
  });

  group('an unpacked ZIP', () {
    Future<void> child(String item, {required String parent}) =>
        db.customStatement(
          'INSERT INTO upload_intents (item_uuid, batch_uuid, '
          'selection_index, display_name, last_state, parent_item_uuid, '
          'local_binding_id, created_at, updated_at, run_id) '
          "VALUES (?, 'batch-1', 1, ?, ?, ?, ?, ?, ?, 'run-1')",
          [
            item,
            '$item.flac',
            'review_ready',
            parent,
            token,
            daysAgo(400),
            daysAgo(400),
          ],
        );

    Future<void> zip({required int updatedAt}) async {
      await intent(
        'zip-1',
        state: 'expanded',
        updatedAt: updatedAt,
        transfer: 'transfer-zip-1',
      );
      await record('batch-1', 'upload_allocation', updatedAt: updatedAt);
      await record('transfer-zip-1', 'upload_content', updatedAt: updatedAt);
    }

    test('31 days old with no file left is pruned with its records and its '
        'done, empty run', () async {
      await run('run-1', state: UploadRunState.done);
      await zip(updatedAt: daysAgo(31));

      await pruner.runOnce(token);

      expect(await ids('upload_intents', 'item_uuid'), isEmpty);
      expect(await ids('durable_submissions', 'operation_uuid'), isEmpty);
      expect(await ids('upload_runs', 'run_id'), isEmpty);
    });

    test('with one file left it is kept at any age', () async {
      await run('run-1', state: UploadRunState.done);
      await zip(updatedAt: daysAgo(400));
      await child('zip-1-a', parent: 'zip-1');

      await pruner.runOnce(token);

      expect(await ids('upload_intents', 'item_uuid'), ['zip-1', 'zip-1-a']);
      expect(await ids('durable_submissions', 'operation_uuid'), [
        'batch-1',
        'transfer-zip-1',
      ]);
      expect(await ids('upload_runs', 'run_id'), ['run-1']);
    });

    test('29 days old with no file left is kept', () async {
      await run('run-1', state: UploadRunState.done);
      await zip(updatedAt: daysAgo(29));

      await pruner.runOnce(token);

      expect(await ids('upload_intents', 'item_uuid'), ['zip-1']);
      expect(await ids('durable_submissions', 'operation_uuid'), [
        'batch-1',
        'transfer-zip-1',
      ]);
    });
  });

  test('a preparing run with no intent is kept', () async {
    await run('run-preparing', state: UploadRunState.preparing);
    await run('run-cancelled', state: UploadRunState.cancelled);
    await run('run-limit', state: UploadRunState.stoppedAtLimit);

    await pruner.runOnce(token);

    expect(await ids('upload_runs', 'run_id'), ['run-preparing']);
  });

  test('a sending run is kept, and so is one waiting for its folder', () async {
    await run('run-sending', state: UploadRunState.sending);
    await run('run-folder', state: UploadRunState.needsFolder);
    await importedWithRecords(
      'item-1',
      updatedAt: daysAgo(31),
      run: 'run-sending',
    );

    await pruner.runOnce(token);

    expect(await ids('upload_intents', 'item_uuid'), isEmpty);
    expect(await ids('upload_runs', 'run_id'), ['run-folder', 'run-sending']);
  });

  test('a record still referenced by a remaining intent of the same batch '
      'is kept', () async {
    await run('run-1', state: UploadRunState.sending);
    await importedWithRecords('item-1', updatedAt: daysAgo(31));
    await intent(
      'item-2',
      state: 'review_ready',
      updatedAt: daysAgo(31),
      operation: 'review-item-2',
      transfer: 'transfer-item-2',
    );
    await record('transfer-item-2', 'upload_content', updatedAt: daysAgo(31));
    await record('review-item-2', 'upload_commit', updatedAt: daysAgo(31));

    await pruner.runOnce(token);

    expect(await ids('upload_intents', 'item_uuid'), ['item-2']);
    expect(await ids('durable_submissions', 'operation_uuid'), [
      'batch-1',
      'review-item-2',
      'transfer-item-2',
    ]);
    expect(await ids('upload_runs', 'run_id'), ['run-1']);
  });

  test("another sign-in's rows are never touched", () async {
    await run(
      'run-other',
      state: UploadRunState.done,
      bindingId: _otherBinding,
    );
    await intent(
      'item-other',
      state: 'imported',
      updatedAt: daysAgo(400),
      batch: 'batch-other',
      run: 'run-other',
      bindingId: _otherBinding,
    );
    await record(
      'batch-other',
      'upload_allocation',
      updatedAt: daysAgo(400),
      bindingId: _otherBinding,
    );

    await pruner.runOnce(token);

    expect(await ids('upload_intents', 'item_uuid'), ['item-other']);
    expect(await ids('durable_submissions', 'operation_uuid'), ['batch-other']);
    expect(await ids('upload_runs', 'run_id'), ['run-other']);
  });

  test('a pass stopped after its intents were pruned and run again leaves '
      'no orphan request record', () async {
    await run('run-1', state: UploadRunState.done);
    await importedWithRecords('item-1', updatedAt: daysAgo(31));

    await intents.pruneEnded(token, updatedBeforeMs: daysAgo(30));
    expect(await ids('upload_intents', 'item_uuid'), isEmpty);
    expect(await ids('durable_submissions', 'operation_uuid'), hasLength(3));

    await pruner.runOnce(token);

    expect(await ids('durable_submissions', 'operation_uuid'), isEmpty);
    expect(await ids('upload_runs', 'run_id'), isEmpty);
  });

  group('remembered digests', () {
    Future<void> digest(
      String path, {
      required int hashedAt,
      String? bindingId,
    }) => db.customStatement(
      'INSERT INTO upload_digest_cache (local_binding_id, source_path, '
      'byte_length, mtime_ms, sha256, hashed_at) VALUES (?, ?, 3, 1000, ?, ?)',
      [bindingId ?? token, path, 'ab' * 32, hashedAt],
    );

    test('a digest hashed 366 days ago is removed, one hashed 364 days ago '
        'is kept, and another sign-in\'s is left alone', () async {
      await digest('/m/old.flac', hashedAt: daysAgo(366));
      await digest('/m/recent.flac', hashedAt: daysAgo(364));
      await digest(
        '/m/other.flac',
        hashedAt: daysAgo(400),
        bindingId: _otherBinding,
      );

      await pruner.runOnce(token);

      expect(await ids('upload_digest_cache', 'source_path'), [
        '/m/other.flac',
        '/m/recent.flac',
      ]);
    });

    test(
      'a list of deletion jobs that cannot be read keeps no old digest',
      () async {
        unfinishedJobs = null;
        await digest('/m/old.flac', hashedAt: daysAgo(366));

        await pruner.runOnce(token);

        expect(await ids('upload_digest_cache', 'source_path'), isEmpty);
      },
    );

    test('a digest is remembered for 365 days', () {
      expect(uploadDigestCacheRetention, const Duration(days: 365));
    });
  });

  group('deletion records', () {
    test('a record 31 days old is kept while the server lists its job as '
        'unfinished, and pruned once it does not', () async {
      await record('job-live', 'track_deletion', updatedAt: daysAgo(31));
      await record('job-ended', 'track_deletion', updatedAt: daysAgo(31));
      unfinishedJobs = {'job-live'};

      await pruner.runOnce(token);

      expect(await ids('durable_submissions', 'operation_uuid'), ['job-live']);
    });

    test('a record 29 days old is kept', () async {
      await record('job-recent', 'track_deletion', updatedAt: daysAgo(29));

      await pruner.runOnce(token);

      expect(await ids('durable_submissions', 'operation_uuid'), [
        'job-recent',
      ]);
    });

    test('when the list of unfinished jobs cannot be read, no deletion '
        'record is pruned while the uploads still are', () async {
      await run('run-1', state: UploadRunState.done);
      await importedWithRecords('item-1', updatedAt: daysAgo(31));
      await record('job-old', 'track_deletion', updatedAt: daysAgo(400));
      unfinishedJobs = null;

      await pruner.runOnce(token);

      expect(await ids('upload_intents', 'item_uuid'), isEmpty);
      expect(await ids('upload_runs', 'run_id'), isEmpty);
      expect(await ids('durable_submissions', 'operation_uuid'), ['job-old']);
    });

    test('a deletion prepared 31 days ago that the server does not list is '
        'kept, and is still sent afterwards', () async {
      final h = await DeleteJobsHarness.create();
      addTearDown(h.dispose);
      await h.verify();
      const frozen =
          '{"operation_uuid":"op-offline","targets":[{"uuid_id":"a",'
          '"base_revision":1}],"confirmed_count":1}';
      await DurableSubmission(
        db: h.db,
        binding: h.binding,
        clock: h.clock,
      ).prepare(
        kind: 'track_deletion',
        operationUuid: 'op-offline',
        frozenBodyJson: frozen,
        bindingToken: h.token,
      );
      final at = h.clock.nowUtcMs() + 31 * _dayMs;
      await UploadRecordPruner(
        intents: UploadIntentStore(
          db: h.db,
          binding: h.binding,
          clock: h.clock,
        ),
        submissions: DurableSubmission(
          db: h.db,
          binding: h.binding,
          clock: h.clock,
        ),
        unfinishedDeletionJobs: () async => <String>{},
        now: () => DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
      ).runOnce(h.token);

      expect([for (final r in await h.submissions()) r['state']], ['prepared']);

      await h.manager.quiesce();
      h.manager = h.build();
      h.manager.request('coldStart');
      await h.pump();

      expect(h.api.callsOf('createJob'), ['createJob op-offline']);
      expect(h.api.createBodies, [frozen]);
    });

    test("another sign-in's deletion records are never touched", () async {
      await record(
        'job-other',
        'track_deletion',
        updatedAt: daysAgo(400),
        bindingId: _otherBinding,
      );

      await pruner.runOnce(token);

      expect(await ids('durable_submissions', 'operation_uuid'), ['job-other']);
    });
  });

  group('when the pass runs', () {
    // testWidgets for its fake clock: `tester.pump(d)` moves the manager's
    // daily timer.

    /// Writes an imported intent of [h]'s sign-in, last updated 31 days
    /// before the harness clock: the next pass prunes it.
    Future<void> oldImported(UploadHarness h, String item) {
      final updatedAt = h.clock.nowUtcMs() - 31 * _dayMs;
      return h.db.customStatement(
        'INSERT INTO upload_intents (item_uuid, batch_uuid, selection_index, '
        'display_name, last_state, local_binding_id, created_at, updated_at) '
        "VALUES (?, 'batch-1', 0, 'a.flac', ?, ?, ?, ?)",
        [item, 'imported', h.token, updatedAt, updatedAt],
      );
    }

    Future<List<String>> items(UploadHarness h) async => [
      for (final r
          in await h.db
              .customSelect('SELECT item_uuid FROM upload_intents ORDER BY 1')
              .get())
        r.read<String>('item_uuid'),
    ];

    testWidgets('a start runs one pass, then one a day and none in between; '
        'none after the manager quiesces; a new start runs one at once', (
      tester,
    ) async {
      final h = await UploadHarness.create();
      expect(UploadRecordPruner.interval, const Duration(days: 1));

      await oldImported(h, 'item-a');
      await h.manager.quiesce();
      h.manager = h.build();
      await tester.pump();
      expect(await items(h), isEmpty, reason: 'the start runs a pass');

      await oldImported(h, 'item-b');
      await tester.pump(const Duration(hours: 23));
      expect(await items(h), ['item-b'], reason: 'none in between');
      await tester.pump(const Duration(hours: 1));
      expect(await items(h), isEmpty, reason: 'one a day');

      await h.manager.quiesce();
      await oldImported(h, 'item-c');
      await tester.pump(const Duration(days: 3));
      expect(await items(h), ['item-c'], reason: 'none after it quiesced');

      h.manager = h.build();
      await tester.pump();
      expect(await items(h), isEmpty, reason: 'nothing is remembered');

      await h.dispose();
    });
  });

  test('a quiesce while a pass is inside its first delete returns only '
      'after the pass has ended', () async {
    final held = _HeldDelete();
    final h = await UploadHarness.create(interceptor: held);
    addTearDown(h.dispose);
    addTearDown(held.release);
    final updatedAt = h.clock.nowUtcMs() - 31 * _dayMs;
    await h.db.customStatement(
      'INSERT INTO upload_intents (item_uuid, batch_uuid, selection_index, '
      'display_name, last_state, local_binding_id, created_at, updated_at) '
      "VALUES ('item-a', 'batch-1', 0, 'a.flac', ?, ?, ?, ?)",
      ['imported', h.token, updatedAt, updatedAt],
    );
    await h.db.customStatement(
      'INSERT INTO durable_submissions (operation_uuid, kind, '
      'local_binding_id, state, created_at, updated_at) '
      "VALUES ('batch-1', 'upload_allocation', ?, 'accepted', ?, ?)",
      [h.token, updatedAt, updatedAt],
    );
    await h.manager.quiesce();
    held.armed = true;
    h.manager = h.build();
    await held.reached.future;

    var returned = false;
    final quiesced = h.manager.quiesce().then((_) => returned = true);
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(returned, isFalse, reason: 'the pass is still inside its delete');

    held.release();
    await quiesced;
    // The pass's last write, the request record no intent references any
    // more, has landed before quiesce returned.
    final left = await h.db
        .customSelect(
          'SELECT item_uuid AS id FROM upload_intents UNION ALL '
          'SELECT operation_uuid AS id FROM durable_submissions',
        )
        .get();
    expect(left, isEmpty);
  });

  test('the retention is the server\'s 30 days', () {
    expect(uploadRetention, const Duration(days: 30));
  });
}

/// Holds the first delete of upload intents, once [armed], until [release].
class _HeldDelete extends QueryInterceptor {
  bool armed = false;
  final reached = Completer<void>();
  final _release = Completer<void>();

  void release() {
    if (!_release.isCompleted) _release.complete();
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (armed && !reached.isCompleted && statement.contains('upload_intents')) {
      reached.complete();
      await _release.future;
    }
    return super.runDelete(executor, statement, args);
  }
}

void _cleanStartTests() {
  group('a start without old records', () {
    test('is handed no row of the files this device holds', () async {
      final counter = RowCounter(
        where: (sql) => sql.contains('upload_intents'),
      );
      final db = testDatabase(interceptor: counter);
      final binding = ServerBindingRepository(db);
      final clock = FakeClock(startUtcMs: _nowMs);
      final token = await seedTestBinding(db, reconciled: true);
      for (var i = 0; i < 3; i++) {
        await db.customStatement(
          'INSERT INTO upload_intents (item_uuid, batch_uuid, '
          'selection_index, display_name, last_state, operation_uuid, '
          'transfer_operation_uuid, local_binding_id, created_at, '
          "updated_at) VALUES ('i$i', 'b$i', 0, 'f', 'allocated', 'o$i', "
          "'t$i', ?, ?, ?)",
          [token, _nowMs, _nowMs],
        );
      }
      final pruner = UploadRecordPruner(
        intents: UploadIntentStore(db: db, binding: binding, clock: clock),
        submissions: DurableSubmission(db: db, binding: binding, clock: clock),
        unfinishedDeletionJobs: () async => const {},
        now: () => DateTime.fromMillisecondsSinceEpoch(_nowMs, isUtc: true),
      );
      counter.counting = true;

      await pruner.runOnce(token);

      expect(counter.rows, 0);
    });
  });
}
