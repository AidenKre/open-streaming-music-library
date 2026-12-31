// The local upload intents: every write asserts the binding in-transaction (a
// late write after a reset or logout is a no-op), and every read is for one
// binding, so rows left by an earlier sign-in are never picked up for sending.
// Rows are asserted through raw SQL, independently of the store's read path.

import 'dart:async' show Completer, unawaited;
import 'dart:io' show File;

import 'package:drift/drift.dart'
    show QueryExecutor, QueryInterceptor, Value, Variable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/providers/providers.dart'
    show databaseProvider, serverBindingRepositoryProvider;
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/clock.dart' show clockProvider;
import 'package:frontend/services/dead_sign_in_records.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_loss_reporter.dart';
import 'package:frontend/services/uploads/upload_manager.dart'
    show uploadIntentStoreProvider;
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/uploads_overview.dart'
    show UploadCounts;
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/fake_uploads_api.dart' show itemJson;
import '../../helpers/query_probes.dart';
import '../../helpers/seed_intents.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';
import '../../helpers/upload_groups.dart';
import '../../helpers/upload_intent_record.dart' show newIntent, seedUploadRun;

Future<List<Map<String, Object?>>> _rows(AppDatabase db) async => [
  for (final r
      in await db
          .customSelect(
            'SELECT item_uuid, batch_uuid, selection_index, display_name, '
            'source_path, source_mtime_ms, expected_sha256, expected_length, '
            'last_state, '
            'last_error_code, transfer_operation_uuid, '
            'local_binding_id, created_at, updated_at '
            'FROM upload_intents ORDER BY item_uuid',
          )
          .get())
    r.data,
];

NewUploadIntent _intent(String item, int index, {String batch = 'b-1'}) =>
    newIntent(item, index: index, batch: batch);

/// The SELECTs against `upload_intents` that [recorder] has captured since
/// its last reset, in order.
List<String> _intentReads(SelectRecorder recorder) => [
  for (final s in recorder.statements)
    if (s.sql.contains('upload_intents')) s.sql,
];

void main() {
  late AppDatabase db;
  late SelectRecorder counter;
  late ServerBindingRepository binding;
  late FakeClock clock;
  late UploadIntentStore store;
  late String token;

  setUp(() async {
    counter = SelectRecorder(capture: true);
    db = testDatabase(interceptor: counter);
    binding = ServerBindingRepository(db);
    clock = FakeClock(startUtcMs: 7000);
    token = await seedTestBinding(db, reconciled: true);
    store = UploadIntentStore(db: db, binding: binding, clock: clock);
  });

  test('inserts a batch of intents under the binding, with the source '
      'descriptor in its three columns and the path never elsewhere', () async {
    await store.insertAll(token, [
      _intent('i-1', 0),
      _intent('i-2', 1),
    ], state: .allocating);

    final rows = await _rows(db);
    expect(rows, [
      {
        'item_uuid': 'i-1',
        'batch_uuid': 'b-1',
        'selection_index': 0,
        'display_name': 'i-1.flac',
        'source_path': '/music/i-1.flac',
        'source_mtime_ms': null,
        'expected_sha256': 'ab' * 32,
        'expected_length': 100,
        'last_state': 'allocating',
        'last_error_code': null,
        'transfer_operation_uuid': null,
        'local_binding_id': token,
        'created_at': 7000,
        'updated_at': 7000,
      },
      {
        'item_uuid': 'i-2',
        'batch_uuid': 'b-1',
        'selection_index': 1,
        'display_name': 'i-2.flac',
        'source_path': '/music/i-2.flac',
        'source_mtime_ms': null,
        'expected_sha256': 'ab' * 32,
        'expected_length': 101,
        'last_state': 'allocating',
        'last_error_code': null,
        'transfer_operation_uuid': null,
        'local_binding_id': token,
        'created_at': 7000,
        'updated_at': 7000,
      },
    ]);
  });

  test('the path and the run are written to their own columns', () async {
    await store.insertAll(token, [
      newIntent(
        'i-1',
        runId: 'run-1',
        descriptor: const UploadSourceDescriptor(
          path: '/music/i-1.flac',
          length: 5,
          sha256: 'ab',
          mtimeMs: 99,
        ),
      ),
      _intent('i-2', 1),
    ], state: .allocating);

    final rows = await db
        .customSelect(
          'SELECT item_uuid, run_id, source_path, '
          'source_mtime_ms FROM upload_intents ORDER BY item_uuid',
        )
        .get();

    expect(rows[0].data, {
      'item_uuid': 'i-1',
      'run_id': 'run-1',
      'source_path': '/music/i-1.flac',
      'source_mtime_ms': 99,
    });
    expect(rows[1].data['run_id'], isNull);
    expect(rows[1].data['source_path'], '/music/i-2.flac');
    final back = await store.find(token, 'i-1');
    expect(back!.runId, 'run-1');
    expect(back.sourcePath, '/music/i-1.flac');
    expect(back.descriptor!.mtimeMs, 99);
  });

  test('findByPath reads one row of this sign-in in one statement', () async {
    await store.insertAll(token, [
      _intent('i-1', 0),
      _intent('i-2', 1),
    ], state: .allocating);

    counter.reset();
    final found = await store.findByPath(token, '/music/i-2.flac');
    final none = await store.findByPath(token, '/music/other.flac');
    final otherSignIn = await store.findByPath(
      'not-this-token',
      '/music/i-2.flac',
    );
    final intentSql = _intentReads(counter);

    expect(found!.itemUuid, 'i-2');
    expect(none, isNull);
    expect(otherSignIn, isNull);
    expect(intentSql, hasLength(3), reason: 'one statement per call');
  });

  test('a token from before a reset or a logout writes nothing', () async {
    await store.insertAll(token, [_intent('i-1', 0)], state: .allocating);
    final before = await _rows(db);

    await binding.rotate(); // logout
    await expectLater(
      store.insertAll(token, [
        _intent('i-2', 0, batch: 'b-2'),
      ], state: .allocating),
      throwsA(isA<BindingFencedException>()),
    );
    await expectLater(
      store.update(token, ['i-1'], lastState: const Value('allocated')),
      throwsA(isA<BindingFencedException>()),
    );
    expect(await _rows(db), before);
  });

  test('update writes only the given columns, under the binding, and moves '
      'updated_at', () async {
    await store.insertAll(token, [
      _intent('i-1', 0),
      _intent('i-2', 1),
    ], state: .allocating);
    clock.advance(const Duration(seconds: 2));

    await store.update(
      token,
      ['i-1'],
      lastState: const Value('allocated'),
      lastErrorCode: const Value('upload_slots_busy'),
      transferOperationUuid: const Value('t-1'),
    );

    final rows = await _rows(db);
    expect(rows[0]['last_state'], 'allocated');
    expect(rows[0]['last_error_code'], 'upload_slots_busy');
    expect(rows[0]['transfer_operation_uuid'], 't-1');
    expect(rows[0]['source_path'], '/music/i-1.flac');
    expect(rows[0]['updated_at'], 9000);
    expect(rows[0]['created_at'], 7000);
    // The other row is untouched.
    expect(rows[1]['last_state'], 'allocating');
    expect(rows[1]['updated_at'], 7000);

    // Explicit null clears; absent keeps.
    await store.update(token, ['i-1'], lastErrorCode: const Value(null));
    final cleared = (await _rows(db))[0];
    expect(cleared['last_error_code'], isNull);
    expect(cleared['transfer_operation_uuid'], 't-1');
  });

  test('update of several items is one change', () async {
    await store.insertAll(token, [
      _intent('i-1', 0),
      _intent('i-2', 1),
    ], state: .allocating);
    await store.update(
      token,
      ['i-1', 'i-2'],
      lastState: Value('rejected'),
      lastErrorCode: const Value('upload_limit_exceeded'),
    );
    expect(
      [for (final r in await _rows(db)) r['last_state']],
      ['rejected', 'rejected'],
    );
  });

  test('reads list only the binding\'s intents, in batch then selection '
      'order, with the descriptor read back', () async {
    await store.insertAll(token, [
      _intent('i-b', 1),
      _intent('i-a', 0),
    ], state: .allocating);
    clock.advance(const Duration(seconds: 1));
    await store.insertAll(token, [
      _intent('i-c', 0, batch: 'b-2'),
    ], state: .allocating);
    // A row left by an earlier sign-in (raw insert under another token).
    await db.customStatement(
      "INSERT INTO upload_intents (item_uuid, batch_uuid, selection_index, "
      "display_name, last_state, local_binding_id, created_at, updated_at) "
      "VALUES ('old', 'b-0', 0, 'old.flac', 'allocated', 'old-token', 1, 1)",
    );

    final intents = await store.forBinding(token);
    expect([for (final i in intents) i.itemUuid], ['i-a', 'i-b', 'i-c']);
    final first = intents.first;
    expect(first.batchUuid, 'b-1');
    expect(first.displayName, 'i-a.flac');
    expect(first.lastState, 'allocating');
    expect(first.descriptor?.path, '/music/i-a.flac');
    expect(first.descriptor?.length, 100);
    expect(first.descriptor?.sha256, 'ab' * 32);
  });

  test('a row whose descriptor is missing reads back with a null '
      'descriptor (the source must be reselected)', () async {
    await store.insertAll(token, [_intent('i-1', 0)], state: .allocated);
    await store.update(token, ['i-1'], source: const Value(null));
    expect((await store.forBinding(token)).single.descriptor, isNull);
  });

  Future<Map<String, Object?>> storedSource(String item) async =>
      (await db
              .customSelect(
                'SELECT source_path, source_mtime_ms FROM upload_intents '
                'WHERE item_uuid = ?',
                variables: [Variable<String>(item)],
              )
              .getSingle())
          .data;

  test(
    'update writes a source into both stored places and clears both',
    () async {
      await store.insertAll(token, [_intent('i-1', 0)], state: .allocated);

      await store.update(
        token,
        ['i-1'],
        source: const Value(
          UploadSourceDescriptor(
            path: '/other/copy.flac',
            length: 100,
            sha256: 'ab',
            mtimeMs: 77,
          ),
        ),
      );
      var stored = await storedSource('i-1');
      expect(stored['source_path'], '/other/copy.flac');
      expect(stored['source_mtime_ms'], 77);
      expect(
        (await store.findByPath(token, '/other/copy.flac'))?.itemUuid,
        'i-1',
      );
      expect(await store.findByPath(token, '/music/i-1.flac'), isNull);

      await store.update(token, ['i-1'], source: const Value(null));
      stored = await storedSource('i-1');
      expect(stored['source_path'], isNull);
      expect(stored['source_mtime_ms'], isNull);
    },
  );

  test('the whole-sign-in watch and the other-sign-in count are gone', () {
    expect(() => (store as dynamic).watch(token), throwsNoSuchMethodError);
    expect(
      () => (store as dynamic).countOtherBindings(token),
      throwsNoSuchMethodError,
    );
  });

  // A row of an earlier sign-in (a rotated binding) is dead. When the current
  // binding's server listing names its item, the item is adopted for the
  // current binding afresh, never re-bound: nothing the dead row held is kept.
  group('a listed item with a row of an earlier sign-in', () {
    UploadItem listed(
      String uuid, {
      String state = 'review_ready',
      String? parent,
      String batch = 'b-1',
    }) => UploadItem.fromJson({
      ...itemJson(uuid, batchUuid: batch, state: state, filename: '$uuid.flac'),
      'parent_item_uuid': parent,
    });

    Future<Map<String, Object?>> rowOf(String uuid) async =>
        (await db
                .customSelect(
                  'SELECT * FROM upload_intents WHERE item_uuid = ?',
                  variables: [Variable.withString(uuid)],
                )
                .getSingle())
            .data;

    Future<String> signOutAndIn() async =>
        (await binding.rotate())!.localBindingId;

    test('top-level: adopted under the current binding, sourceless, with no '
        'digest, operations or draft', () async {
      await store.insertAll(token, [_intent('i-1', 0)], state: .transferring);
      await store.update(
        token,
        ['i-1'],
        lastState: const Value('review_ready'),
        operationUuid: const Value('op-1'),
        transferOperationUuid: const Value('t-1'),
        reviewGeneration: const Value(1),
        draftJson: const Value('{"title":"Mine"}'),
      );
      final current = await signOutAndIn();

      await store.adoptListedItems(current, [listed('i-1')]);

      final r = await rowOf('i-1');
      expect(r['local_binding_id'], current);
      expect(r['last_state'], 'review_ready');
      expect(r['source_path'], isNull);
      expect(r['expected_sha256'], isNull);
      expect(r['operation_uuid'], isNull);
      expect(r['transfer_operation_uuid'], isNull);
      expect(r['review_generation'], isNull);
      expect(r['draft_json'], isNull);
      expect(
        [for (final i in await store.forBinding(current)) i.itemUuid],
        ['i-1'],
      );
    });

    test(
      'a ZIP child of an adopted archive, listed with or without it',
      () async {
        await store.insertAll(token, [_intent('zip', 0)], state: .allocated);
        await store.adoptChildren(token, [
          listed('c-1', parent: 'zip'),
          listed('c-2', parent: 'zip'),
        ]);
        final current = await signOutAndIn();

        await store.adoptListedItems(current, [
          listed('zip', state: 'expanded'),
          listed('c-1', parent: 'zip'),
        ]);
        await store.adoptListedItems(current, [listed('c-2', parent: 'zip')]);

        for (final uuid in ['zip', 'c-1', 'c-2']) {
          final r = await rowOf(uuid);
          expect(r['local_binding_id'], current, reason: uuid);
          expect(r['source_path'], isNull, reason: uuid);
          expect(r['expected_sha256'], isNull, reason: uuid);
        }
        expect((await rowOf('c-2'))['parent_item_uuid'], 'zip');
      },
    );

    test('a row of the current binding is never replaced', () async {
      await store.insertAll(token, [_intent('i-1', 0)], state: .reviewReady);
      final before = await rowOf('i-1');

      await store.adoptListedItems(token, [listed('i-1', state: 'failed')]);

      expect(await rowOf('i-1'), before);
    });

    test(
      'a dead row the listing does not name stays dead: never shown',
      () async {
        await store.insertAll(token, [
          _intent('i-1', 0),
          _intent('i-2', 1),
        ], state: .reviewReady);
        final current = await signOutAndIn();

        await store.adoptListedItems(current, [listed('i-1')]);

        expect(
          [for (final i in await store.forBinding(current)) i.itemUuid],
          ['i-1'],
        );
        expect((await rowOf('i-2'))['local_binding_id'], token);
      },
    );

    // A log-out that kept its unsent work leaves its rows under the old
    // token until the same user's take-over moves them. A take-over that
    // failed must not let an adoption destroy them first.
    group('while a log-out kept its records', () {
      late DeadSignInRecords records;
      late UploadIntentStore keptAware;

      setUp(() {
        SharedPreferences.setMockInitialValues({});
        records = DeadSignInRecords(db: db, binding: binding);
        keptAware = UploadIntentStore(
          db: db,
          binding: binding,
          clock: clock,
          keptTokens: records.keptTokens,
        );
      });

      test('a kept row is left for the take-over, which gives it back with '
          'its source and draft', () async {
        await store.insertAll(token, [_intent('i-1', 0)], state: .allocated);
        await store.update(token, [
          'i-1',
        ], draftJson: const Value('{"title":"Mine"}'));
        final pathBefore = (await rowOf('i-1'))['source_path'];
        await records.keepForNextLogin(token);
        final current = await signOutAndIn();

        await keptAware.adoptListedItems(current, [
          listed('i-1', state: 'allocated'),
        ]);
        await records.takeOver(current);

        final r = await rowOf('i-1');
        expect(r['local_binding_id'], current);
        expect(r['last_state'], 'allocated');
        expect(r['source_path'], isNotNull);
        expect(r['source_path'], pathBefore);
        expect(r['draft_json'], '{"title":"Mine"}');
      });

      test(
        "the app's own store, from its provider, leaves a kept row alone",
        () async {
          final container = ProviderContainer(
            overrides: [
              databaseProvider.overrideWithValue(db),
              serverBindingRepositoryProvider.overrideWithValue(binding),
              clockProvider.overrideWithValue(clock),
            ],
          );
          addTearDown(container.dispose);
          await store.insertAll(token, [_intent('i-1', 0)], state: .allocated);
          await store.update(token, [
            'i-1',
          ], draftJson: const Value('{"title":"Mine"}'));
          final pathBefore = (await rowOf('i-1'))['source_path'];
          await container
              .read(deadSignInRecordsProvider)
              .keepForNextLogin(token);
          final current = await signOutAndIn();

          await container.read(uploadIntentStoreProvider).adoptListedItems(
            current,
            [listed('i-1', state: 'allocated')],
          );

          final r = await rowOf('i-1');
          expect(r['local_binding_id'], token);
          expect(r['last_state'], 'allocated');
          expect(r['source_path'], isNotNull);
          expect(r['source_path'], pathBefore);
          expect(r['draft_json'], '{"title":"Mine"}');
        },
      );

      test(
        'a row of a token that was not kept is still adopted afresh',
        () async {
          await store.insertAll(token, [_intent('i-1', 0)], state: .allocated);
          await records.keepForNextLogin('another-sign-in');
          final current = await signOutAndIn();

          await keptAware.adoptListedItems(current, [
            listed('i-1', state: 'allocated'),
          ]);

          final r = await rowOf('i-1');
          expect(r['local_binding_id'], current);
          expect(r['last_state'], 'on_other_device');
          expect(r['source_path'], isNull);
        },
      );
    });
  });

  group('watchRunCounts', () {
    Future<void> insertMany(
      String binding,
      String run,
      Map<String, int> perState, {
      String prefix = '',
    }) async {
      // One statement per state; the numbering runs on across the states.
      var n = 0;
      for (final e in perState.entries) {
        await seedIntentSequence(
          db,
          e.value,
          projection:
              "?2 || (?3 + k), ?4, ?3 + k + 1, 'f' || (?3 + k + 1) || '.flac', "
              '?5, ?6, 1, 1, ?7, NULL, NULL, NULL',
          variables: [
            Variable<String>('$prefix$run-'),
            Variable<int>(n),
            Variable<String>('$prefix$run-batch'),
            Variable<String>(e.key),
            Variable<String>(binding),
            Variable<String>(run),
          ],
        );
        n += e.value;
      }
    }

    test('50,000 intents in two runs: the counts per run and state come '
        'from one grouped query through the run index', () async {
      await insertMany(token, 'run-a', {
        'imported': 20000,
        'allocated': 5000,
        'failed': 1,
      });
      await insertMany(token, 'run-b', {'review_ready': 24998, 'imported': 1});
      await insertMany('another-sign-in', 'run-a', {
        'imported': 7,
      }, prefix: 'x-');
      await insertMany('another-sign-in', 'run-c', {'failed': 3}, prefix: 'x-');

      counter.reset();
      final counts = await store.watchRunCounts(token).first;
      final intentSql = _intentReads(counter);

      expect(counts, {
        'run-a': {
          UploadItemState.imported: 20000,
          UploadItemState.allocated: 5000,
          UploadItemState.failed: 1,
        },
        'run-b': {
          UploadItemState.reviewReady: 24998,
          UploadItemState.imported: 1,
        },
      });
      expect(intentSql, hasLength(1));
      final plan = await db
          .customSelect(
            'EXPLAIN QUERY PLAN ${intentSql.single}',
            variables: [Variable<String>(token)],
          )
          .get();
      final details = [for (final r in plan) r.read<String>('detail')];
      expect(
        details.any((d) => d.contains('idx_upload_intents_run')),
        isTrue,
        reason: 'read through the run index:\n$details',
      );
      expect(
        details.where((d) => d.startsWith('SCAN upload_intents')),
        isEmpty,
        reason: 'no scan of the intents:\n$details',
      );
    });

    testWidgets('a change of a state is emitted again', (tester) async {
      await insertMany(token, 'run-a', {'allocated': 2});
      final seen = <Map<String, Map<UploadItemState, int>>>[];
      final sub = store.watchRunCounts(token).listen(seen.add);
      await tester.pump();
      await db.customUpdate(
        "UPDATE upload_intents SET last_state = 'imported' "
        "WHERE item_uuid = 'run-a-0'",
        updates: {db.uploadIntents},
      );
      await tester.pump(UploadIntentStore.countGap);
      expect(seen.last, {
        'run-a': {UploadItemState.allocated: 1, UploadItemState.imported: 1},
      });
      unawaited(sub.cancel());
      await tester.pump();
    });
  });

  group('watchRunCounts emission', () {
    testWidgets('a write that changes no count emits nothing', (tester) async {
      await db.batch((b) {
        for (var k = 0; k < 2; k++) {
          b.insert(
            db.uploadIntents,
            UploadIntentsCompanion.insert(
              itemUuid: 'quiet-$k',
              batchUuid: 'quiet-batch',
              selectionIndex: k,
              displayName: 'f$k.flac',
              lastState: 'allocated',
              localBindingId: token,
              createdAt: 1,
              updatedAt: 1,
              runId: const Value('quiet-run'),
            ),
          );
        }
      });
      final seen = <Map<String, Map<UploadItemState, int>>>[];
      final sub = store.watchRunCounts(token).listen(seen.add);
      await tester.pump();
      expect(seen, hasLength(1));

      await db.customUpdate(
        'UPDATE upload_intents SET updated_at = 99 '
        "WHERE item_uuid = 'quiet-0'",
        updates: {db.uploadIntents},
      );
      await tester.pump(UploadIntentStore.countGap);

      expect(seen, hasLength(1), reason: 'no count changed, so no emission');
      unawaited(sub.cancel());
      await tester.pump();
    });

    test('a write to a run row runs no grouped count again', () async {
      await seedUploadRun(
        db,
        runId: 'quiet-run',
        bindingToken: token,
        state: 'preparing',
        filesPrepared: 1,
      );
      await db
          .into(db.uploadIntents)
          .insert(
            UploadIntentsCompanion.insert(
              itemUuid: 'quiet-0',
              batchUuid: 'quiet-batch',
              selectionIndex: 0,
              displayName: 'f0.flac',
              lastState: 'allocated',
              localBindingId: token,
              createdAt: 1,
              updatedAt: 1,
              runId: const Value('quiet-run'),
            ),
          );
      final loaded = Completer<void>();
      final changed = Completer<void>();
      final sub = store.watchRunCounts(token).listen((counts) {
        if (!loaded.isCompleted) loaded.complete();
        if (counts['quiet-run']?[UploadItemState.imported] == 1 &&
            !changed.isCompleted) {
          changed.complete();
        }
      });
      addTearDown(sub.cancel);
      await loaded.future;
      counter.reset();

      await db.customUpdate(
        'UPDATE upload_runs SET files_prepared = 5, updated_at = 2 '
        "WHERE run_id = 'quiet-run'",
        updates: {db.uploadRuns},
      );
      // A real change of a count afterwards: when it has been emitted, a
      // re-run caused by the run row would have run before it.
      await db.customUpdate(
        "UPDATE upload_intents SET last_state = 'imported' "
        "WHERE item_uuid = 'quiet-0'",
        updates: {db.uploadIntents},
      );
      await changed.future;

      expect(
        _intentReads(counter).where((sql) => sql.contains('GROUP BY')),
        hasLength(1),
        reason: 'only the change of the intent ran the grouped count',
      );
    });
  });

  group('watchStateCounts', () {
    Future<void> insertMany(
      String binding,
      Map<String, int> perState, {
      String? run,
      String prefix = '',
    }) async {
      // One statement per state; the numbering runs on across the states.
      var n = 0;
      for (final e in perState.entries) {
        await seedIntentSequence(
          db,
          e.value,
          projection:
              "?2 || (?3 + k), ?4, ?3 + k + 1, 'f' || (?3 + k + 1) || '.flac', "
              '?5, ?6, 1, 1, ?7, NULL, NULL, NULL',
          variables: [
            Variable<String>('$prefix${run ?? 'none'}-'),
            Variable<int>(n),
            Variable<String>('$prefix${run ?? 'none'}-batch'),
            Variable<String>(e.key),
            Variable<String>(binding),
            Variable<String>(run),
          ],
        );
        n += e.value;
      }
    }

    test('50,000 intents, with and without a run: the counts per state come '
        'from one grouped query through the state index', () async {
      await insertMany(token, {'imported': 20000, 'allocated': 5000}, run: 'r');
      await insertMany(token, {'imported': 24998, 'failed': 2});
      await insertMany('another-sign-in', {'imported': 7}, prefix: 'x-');

      counter.reset();
      final counts = await store.watchStateCounts(token).first;
      final intentSql = _intentReads(counter);

      expect(counts, {
        UploadItemState.imported: 44998,
        UploadItemState.allocated: 5000,
        UploadItemState.failed: 2,
      });
      expect(intentSql, hasLength(1));
      final plan = await db
          .customSelect(
            'EXPLAIN QUERY PLAN ${intentSql.single}',
            variables: [Variable<String>(token)],
          )
          .get();
      final details = [for (final r in plan) r.read<String>('detail')];
      expect(
        details.any((d) => d.contains('idx_upload_intents_state')),
        isTrue,
        reason: 'read through the state index:\n$details',
      );
      expect(
        details.where((d) => d.startsWith('SCAN upload_intents')),
        isEmpty,
        reason: 'no scan of the intents:\n$details',
      );
    });

    testWidgets(
      'emits when a count changes, not when only another column does',
      (tester) async {
        await insertMany(token, {'allocated': 2});
        final seen = <Map<UploadItemState, int>>[];
        final sub = store.watchStateCounts(token).listen(seen.add);
        await tester.pump();
        expect(seen, [
          {UploadItemState.allocated: 2},
        ]);
        await db.customUpdate(
          "UPDATE upload_intents SET display_name = 'renamed.flac' "
          "WHERE item_uuid = 'none-0'",
          updates: {db.uploadIntents},
        );
        await tester.pump(UploadIntentStore.countGap);
        expect(seen, hasLength(1));
        await db.customUpdate(
          "UPDATE upload_intents SET last_state = 'imported' "
          "WHERE item_uuid = 'none-0'",
          updates: {db.uploadIntents},
        );
        await tester.pump(UploadIntentStore.countGap);
        expect(seen.last, {
          UploadItemState.allocated: 1,
          UploadItemState.imported: 1,
        });
        expect(seen, hasLength(2));
        unawaited(sub.cancel());
        await tester.pump();
      },
    );

    test("another sign-in's intents never count", () async {
      await insertMany('another-sign-in', {'imported': 3}, prefix: 'x-');
      expect(await store.watchStateCounts(token).first, isEmpty);
    });

    testWidgets('a hundred single-row writes within a tenth of a second run '
        'the grouped statement at most three times and end on the final '
        'counts', (tester) async {
      await insertMany(token, {'allocated': 100});
      counter.reset();
      final seen = <Map<UploadItemState, int>>[];
      final sub = store.watchStateCounts(token).listen(seen.add);
      await tester.pump();
      for (var i = 0; i < 100; i++) {
        await db.customUpdate(
          "UPDATE upload_intents SET last_state = 'imported' "
          "WHERE item_uuid = 'none-$i'",
          updates: {db.uploadIntents},
        );
        await tester.pump(const Duration(milliseconds: 1));
      }
      await tester.pump(const Duration(seconds: 1));

      expect(
        counter.countMatching((sql) => sql == UploadIntentStore.stateCountsSql),
        lessThanOrEqualTo(3),
      );
      expect(seen.last, {UploadItemState.imported: 100});
      unawaited(sub.cancel());
      await tester.pump();
    });
  });

  group('watchTopLevelCounts', () {
    Future<void> insertRow(
      String item,
      String state, {
      String binding = '',
      String batch = 'b-1',
      String? parent,
      String? code,
      String? sha256,
      int index = 0,
      String? runId,
    }) => db
        .into(db.uploadIntents)
        .insert(
          UploadIntentsCompanion.insert(
            itemUuid: item,
            batchUuid: batch,
            selectionIndex: index,
            displayName: '$item.flac',
            lastState: state,
            localBindingId: binding.isEmpty ? token : binding,
            createdAt: 1,
            updatedAt: 1,
            parentItemUuid: Value(parent),
            lastErrorCode: Value(code),
            expectedSha256: Value(sha256),
            runId: Value(runId),
          ),
        );

    test("one ZIP of 1,000 files counts its parent once, the files never, "
        'in one grouped statement through the index of the list', () async {
      await insertRow('zip', 'expanded', sha256: 'aa');
      await db.batch((b) {
        for (var k = 0; k < 1000; k++) {
          b.insert(
            db.uploadIntents,
            UploadIntentsCompanion.insert(
              itemUuid: 'child-$k',
              batchUuid: 'b-1',
              selectionIndex: k,
              displayName: 'c$k.flac',
              lastState: 'review_ready',
              localBindingId: token,
              createdAt: 1,
              updatedAt: 1,
              parentItemUuid: const Value('zip'),
            ),
          );
        }
      });
      await insertRow('other', 'imported', binding: 'another-sign-in');

      counter.reset();
      final counts = await store.watchTopLevelCounts(token).first;
      final intentSql = _intentReads(counter);

      expect(counts, groupsByState({.expanded: 1}));
      expect(intentSql, hasLength(1));
      final plan = await db
          .customSelect(
            'EXPLAIN QUERY PLAN ${intentSql.single}',
            variables: [Variable<String>(token)],
          )
          .get();
      final details = [for (final r in plan) r.read<String>('detail')];
      expect(
        details.first,
        contains('COVERING INDEX idx_upload_intents_order'),
        reason: 'read through the index of the list:\n$details',
      );
      expect(
        details.where((d) => d.startsWith('SCAN upload_intents')),
        isEmpty,
        reason: 'no scan of the intents:\n$details',
      );
    });

    test('a refused review and an adopted on_other_device row are groups of '
        'their own; a row whose bytes are here keeps its state', () async {
      await insertRow('a', 'review_ready', code: 'upload_library_changed');
      await insertRow('b', 'review_ready');
      await insertRow('c', 'on_other_device', batch: 'b-7');
      await insertRow('d', 'on_other_device', batch: 'b-7');
      await insertRow('e', 'on_other_device', batch: 'b-8');
      await insertRow('f', 'on_other_device', sha256: 'aa');
      await insertRow('g', 'failed', code: 'upload_library_changed');

      expect(await store.watchTopLevelCounts(token).first, {
        const RefusedReviewUploads(): 1,
        const OtherDeviceUploads('b-7'): 2,
        const OtherDeviceUploads('b-8'): 1,
        ...groupsByState({.reviewReady: 1, .onOtherDevice: 1, .failed: 1}),
      });
    });

    test('the files of a run waiting for its folder are a group of their '
        'own, and the header says so instead of in progress', () async {
      await seedUploadRun(
        db,
        runId: 'r-wait',
        bindingToken: token,
        state: 'needs_folder',
      );
      await seedUploadRun(
        db,
        runId: 'r-send',
        bindingToken: token,
        state: 'sending',
      );
      await insertRow(
        'w1',
        'allocated',
        batch: 'b-w',
        runId: 'r-wait',
        index: 0,
      );
      await insertRow(
        'w2',
        'allocating',
        batch: 'b-w',
        runId: 'r-wait',
        index: 1,
      );
      await insertRow(
        'w3',
        'needs_reselect',
        batch: 'b-w',
        runId: 'r-wait',
        index: 2,
      );
      await insertRow(
        'w4',
        'imported',
        batch: 'b-w',
        runId: 'r-wait',
        index: 3,
      );
      await insertRow(
        's1',
        'allocated',
        batch: 'b-s',
        runId: 'r-send',
        index: 4,
      );
      await insertRow('n1', 'allocated', index: 5);

      final counts = await store.watchTopLevelCounts(token).first;

      expect(counts, {
        const WaitingForFolderUploads(): 3,
        ...groupsByState({.imported: 1, .allocated: 2}),
      });
      final waiting = UploadCounts.fromTopLevelCounts(
        {const WaitingForFolderUploads(): 3},
        online: true,
        otherDeviceSending: const {},
      );
      expect(waiting.summaryText, '3 files · 3 waiting for the folder');
      expect(waiting.inProgress, 0);
      expect(
        UploadCounts.fromTopLevelCounts(
          {const WaitingForFolderUploads(): 1},
          online: true,
          otherDeviceSending: const {},
        ).summaryText,
        '1 file · 1 waiting for the folder',
      );
    });

    testWidgets(
      'the group follows the run: once its folder is back, the files are '
      'in progress again',
      (tester) async {
        await seedUploadRun(
          db,
          runId: 'r-wait',
          bindingToken: token,
          state: 'needs_folder',
        );
        await insertRow('w1', 'allocated', batch: 'b-w', runId: 'r-wait');
        final seen = <Map<UploadGroup, int>>[];
        final sub = store.watchTopLevelCounts(token).listen(seen.add);
        await tester.pump();
        expect(seen.last, {const WaitingForFolderUploads(): 1});

        await (db.update(db.uploadRuns)..where((r) => r.runId.equals('r-wait')))
            .write(const UploadRunsCompanion(state: Value('sending')));
        await tester.pump(UploadIntentStore.countGap);

        expect(seen.last, groupsByState({.allocated: 1}));
        unawaited(sub.cancel());
        await tester.pump();
      },
    );

    testWidgets(
      'emits when a count changes, not when only another column does',
      (tester) async {
        await insertRow('a', 'allocated');
        final seen = <Map<UploadGroup, int>>[];
        final sub = store.watchTopLevelCounts(token).listen(seen.add);
        await tester.pump();
        expect(seen, [
          groupsByState({.allocated: 1}),
        ]);
        await db.customUpdate(
          "UPDATE upload_intents SET display_name = 'renamed.flac' "
          "WHERE item_uuid = 'a'",
          updates: {db.uploadIntents},
        );
        await tester.pump(UploadIntentStore.countGap);
        expect(seen, hasLength(1));
        unawaited(sub.cancel());
        await tester.pump();
      },
    );
  });

  group('watchBatches of one batch', () {
    test('the intents of one batch of this sign-in, in the display order, '
        'through the batch index', () async {
      await store.insertAll(token, [
        _intent('a', 0),
        _intent('b', 1),
        _intent('c', 0, batch: 'b-2'),
      ], state: .allocating);
      await db
          .into(db.uploadIntents)
          .insert(
            UploadIntentsCompanion.insert(
              itemUuid: 'other',
              batchUuid: 'b-1',
              selectionIndex: 0,
              displayName: 'other.flac',
              lastState: 'allocating',
              localBindingId: 'another-sign-in',
              createdAt: 1,
              updatedAt: 1,
            ),
          );

      counter.reset();
      final rows = await store.watchBatches(token, ['b-1']).first;
      final intentSql = _intentReads(counter);

      expect([for (final r in rows) r.itemUuid], ['a', 'b']);
      expect(intentSql, hasLength(1));
      final plan = await db
          .customSelect(
            'EXPLAIN QUERY PLAN ${intentSql.single}',
            variables: [Variable<String>(token), Variable<String>('b-1')],
          )
          .get();
      final details = [for (final r in plan) r.read<String>('detail')];
      expect(
        details.any((d) => d.contains('idx_upload_intents_batch')),
        isTrue,
        reason: 'read through the batch index:\n$details',
      );
      expect(
        details.where((d) => d.startsWith('SCAN upload_intents')),
        isEmpty,
        reason: 'no scan of the intents:\n$details',
      );
    });

    test('a write to another batch does not emit again', () async {
      await store.insertAll(token, [_intent('a', 0)], state: .allocating);
      final seen = <List<String>>[];
      final sub = store
          .watchBatches(token, ['b-1'])
          .listen((rows) => seen.add([for (final r in rows) r.itemUuid]));
      addTearDown(sub.cancel);
      await pumpEventQueue();
      expect(seen, [
        ['a'],
      ]);
      await store.insertAll(token, [
        _intent('z', 0, batch: 'b-2'),
      ], state: .allocating);
      await pumpEventQueue();
      expect(seen.last, ['a']);
    });
  });

  group('watchBatches', () {
    Future<void> otherSignIn(String uuid, String batch) => db
        .into(db.uploadIntents)
        .insert(
          UploadIntentsCompanion.insert(
            itemUuid: uuid,
            batchUuid: batch,
            selectionIndex: 0,
            displayName: '$uuid.flac',
            lastState: 'allocating',
            localBindingId: 'another-sign-in',
            createdAt: 1,
            updatedAt: 1,
          ),
        );

    Future<List<String>> planOf(String sql, List<Variable> variables) async {
      final plan = await db
          .customSelect('EXPLAIN QUERY PLAN $sql', variables: variables)
          .get();
      return [for (final r in plan) r.read<String>('detail')];
    }

    test('the intents of the listed batches of this sign-in, in the display '
        'order, in one statement through the batch index', () async {
      await store.insertAll(token, [
        _intent('a', 0),
        _intent('b', 1),
        _intent('c', 0, batch: 'b-2'),
        _intent('d', 0, batch: 'b-3'),
      ], state: .allocating);
      await otherSignIn('other', 'b-1');

      counter.reset();
      final rows = await store.watchBatches(token, ['b-1', 'b-2']).first;
      final intentSql = _intentReads(counter);

      expect([for (final r in rows) r.itemUuid], ['a', 'b', 'c']);
      expect(intentSql, hasLength(1));
      final details = await planOf(intentSql.single, [
        Variable<String>(token),
        Variable<String>('b-1'),
        Variable<String>('b-2'),
      ]);
      expect(
        details.any((d) => d.contains('idx_upload_intents_batch')),
        isTrue,
        reason: 'read through the batch index:\n$details',
      );
      expect(
        details.where((d) => d.startsWith('SCAN upload_intents')),
        isEmpty,
        reason: 'no scan of the intents:\n$details',
      );
    });

    testWidgets('a write to a listed batch is emitted again', (tester) async {
      await store.insertAll(token, [
        _intent('a', 0),
        _intent('c', 0, batch: 'b-2'),
      ], state: .allocating);
      final seen = <List<UploadIntentRecord>>[];
      final sub = store.watchBatches(token, ['b-1', 'b-2']).listen(seen.add);
      await tester.pump();
      expect(seen, hasLength(1));

      await store.update(token, ['c'], lastState: const Value('allocated'));
      await tester.pump(UploadIntentStore.countGap);
      final c = seen.last.singleWhere((r) => r.itemUuid == 'c');
      expect(c.lastState, 'allocated');
      unawaited(sub.cancel());
      await tester.pump();
    });

    test('more batches than one statement binds: one statement over this '
        'sign-in, kept to the listed batches', () async {
      await store.insertAll(token, [
        _intent('first', 0, batch: 'k-0'),
        _intent('last', 0, batch: 'k-500'),
        _intent('elsewhere', 0, batch: 'not-listed'),
      ], state: .allocating);
      final listed = [for (var n = 0; n <= 500; n++) 'k-$n'];

      counter.reset();
      final rows = await store.watchBatches(token, listed).first;
      final intentSql = _intentReads(counter);

      expect([for (final r in rows) r.itemUuid], ['first', 'last']);
      expect(intentSql, hasLength(1));
      expect(intentSql.single, isNot(contains('IN (')));
      final details = await planOf(intentSql.single, [Variable<String>(token)]);
      expect(
        details.where((d) => d.startsWith('SCAN upload_intents')),
        isEmpty,
        reason: 'no scan of the intents:\n$details',
      );
    });

    test('an empty list emits nothing to read', () async {
      await store.insertAll(token, [_intent('a', 0)], state: .allocating);

      counter.reset();
      final rows = await store.watchBatches(token, const []).first;

      expect(rows, isEmpty);
      expect(_intentReads(counter), isEmpty);
    });
  });

  group('forBindingInStates', () {
    test('reads the rows of the given states of this sign-in, in the display '
        'order, through the state index', () async {
      await store.insertAll(token, [
        _intent('a', 0),
        _intent('b', 1),
        _intent('c', 2, batch: 'b-2'),
      ], state: .allocating);
      await db.customUpdate(
        "UPDATE upload_intents SET last_state = 'imported' "
        "WHERE item_uuid = 'b'",
        updates: {db.uploadIntents},
      );
      await db
          .into(db.uploadIntents)
          .insert(
            UploadIntentsCompanion.insert(
              itemUuid: 'other',
              batchUuid: 'b-9',
              selectionIndex: 0,
              displayName: 'other.flac',
              lastState: 'allocating',
              localBindingId: 'another-sign-in',
              createdAt: 1,
              updatedAt: 1,
            ),
          );

      counter.reset();
      final rows = await store.forBindingInStates(token, {
        UploadItemState.allocating,
        UploadItemState.cancelling,
      });
      final intentSql = _intentReads(counter);

      expect([for (final r in rows) r.itemUuid], ['a', 'c']);
      expect(intentSql, hasLength(1));
      final plan = await db
          .customSelect(
            'EXPLAIN QUERY PLAN ${intentSql.single}',
            variables: [
              Variable<String>(token),
              Variable<String>('allocating'),
              Variable<String>('cancelling'),
            ],
          )
          .get();
      final details = [for (final r in plan) r.read<String>('detail')];
      expect(
        details.any((d) => d.contains('idx_upload_intents_state')),
        isTrue,
        reason: 'read through the state index:\n$details',
      );
      expect(
        details.where((d) => d.startsWith('SCAN upload_intents')),
        isEmpty,
        reason: 'no scan of the intents:\n$details',
      );
    });

    test('forRun reads only the rows of that run of this sign-in, narrowed '
        'by states, in one statement through the run index', () async {
      Future<void> row(
        String item,
        String run,
        String state, {
        String? binding,
      }) => db
          .into(db.uploadIntents)
          .insert(
            UploadIntentsCompanion.insert(
              itemUuid: item,
              batchUuid: 'b-$run',
              selectionIndex: 0,
              displayName: '$item.flac',
              lastState: state,
              localBindingId: binding ?? token,
              createdAt: 1,
              updatedAt: 1,
              runId: Value(run),
            ),
          );
      await row('a', 'run-1', 'allocating');
      await row('b', 'run-1', 'imported');
      await row('c', 'run-1', 'cancelling');
      await row('d', 'run-2', 'allocating');
      await row('x', 'run-1', 'allocating', binding: 'another-sign-in');

      expect(
        [for (final r in await store.forRun(token, 'run-1')) r.itemUuid]
          ..sort(),
        ['a', 'b', 'c'],
      );

      counter.reset();
      final narrowed = await store.forRun(
        token,
        'run-1',
        states: {UploadItemState.allocating, UploadItemState.cancelling},
      );
      final intentSql = _intentReads(counter);

      expect([for (final r in narrowed) r.itemUuid]..sort(), ['a', 'c']);
      expect(intentSql, hasLength(1));
      final plan = await db
          .customSelect(
            'EXPLAIN QUERY PLAN ${intentSql.single}',
            variables: [
              Variable<String>(token),
              Variable<String>('run-1'),
              Variable<String>('allocating'),
              Variable<String>('cancelling'),
            ],
          )
          .get();
      final details = [for (final r in plan) r.read<String>('detail')];
      expect(
        details.any((d) => d.contains('idx_upload_intents_run')),
        isTrue,
        reason: 'read through the run index:\n$details',
      );
      expect(
        details.where((d) => d.startsWith('SCAN upload_intents')),
        isEmpty,
        reason: 'no scan of the intents:\n$details',
      );
    });

    test('countInStates counts without reading rows', () async {
      await store.insertAll(token, [
        _intent('a', 0),
        _intent('b', 1),
      ], state: .allocated);
      expect(
        await store.countInStates(token, {
          UploadItemState.allocated,
          UploadItemState.transferring,
        }),
        2,
      );
      expect(await store.countInStates(token, {UploadItemState.imported}), 0);
    });

    test('countInStates leaves out the rows of a run in the excluded state, '
        'in one statement through the state index', () async {
      final runs = UploadRunStore(db: db, binding: binding, clock: clock);
      final waiting = await runs.create(
        token,
        kind: 'folder',
        label: 'Music',
        autoImport: false,
        filesFound: 2,
      );
      final other = await runs.create(
        token,
        kind: 'folder',
        label: 'Other',
        autoImport: false,
        filesFound: 1,
      );
      await runs.update(token, waiting.runId, state: 'needs_folder');
      NewUploadIntent inRun(String item, int index, String? run) =>
          newIntent(item, index: index, batch: 'b-$item', runId: run);
      await store.insertAll(token, [
        inRun('w-1', 0, waiting.runId),
        inRun('w-2', 1, waiting.runId),
        inRun('o-1', 2, other.runId),
        inRun('none', 3, null),
      ], state: .allocated);

      expect(
        await store.countInStates(token, {
          UploadItemState.allocated,
          UploadItemState.transferring,
        }),
        4,
      );
      counter.reset();
      final counted = await store.countInStates(token, {
        UploadItemState.allocated,
        UploadItemState.transferring,
      }, excludeRunsInState: 'needs_folder');
      final intentSql = _intentReads(counter);
      expect(counted, 2);
      expect(intentSql, hasLength(1));

      final plan = await db
          .customSelect(
            'EXPLAIN QUERY PLAN ${intentSql.single}',
            variables: [
              Variable<String>(token),
              Variable<String>('allocated'),
              Variable<String>('transferring'),
              Variable<String>(token),
              Variable<String>('needs_folder'),
            ],
          )
          .get();
      final details = [for (final r in plan) r.read<String>('detail')];
      expect(
        details.any((d) => d.contains('idx_upload_intents_state')),
        isTrue,
        reason: 'read through the state index:\n$details',
      );
      expect(
        details.where((d) => d.startsWith('SCAN upload_intents')),
        isEmpty,
        reason: 'no scan of the intents:\n$details',
      );
    });
  });

  group('page, watchPage and the list\'s row count', () {
    /// The list's row count: the sum of the grouped top-level counts.
    Future<int> rowCount() async =>
        (await store.watchTopLevelCounts(token).first).values.fold<int>(
          0,
          (a, b) => a + b,
        );

    /// [count] rows for [binding]: createdAt rises with the index so the
    /// display order is the index order; every tenth row is a ZIP's file.
    Future<void> insertRows(String binding, int count, {String prefix = ''}) =>
        seedIntentSequence(
          db,
          count,
          projection:
              "?2 || printf('%06d', k), ?2 || 'batch-' || (k / 100), k % 100, "
              "'f' || k || '.flac', 'imported', ?3, 1000 + k, 1, NULL, "
              "CASE WHEN k % 10 = 9 THEN ?2 || 'zip' END, NULL, NULL",
          variables: [Variable<String>(prefix), Variable<String>(binding)],
        );

    Future<List<String>> planOf(String statement, List<Object?> args) async {
      final plan = await db
          .customSelect(
            'EXPLAIN QUERY PLAN $statement',
            variables: [for (final a in args) Variable<Object>(a!)],
          )
          .get();
      return [for (final r in plan) r.read<String>('detail')];
    }

    test('a page is the sign-in\'s top-level rows in the list order, one '
        'statement, served by the order index with no sort', () async {
      await insertRows(token, 300);
      await insertRows('another-sign-in', 50, prefix: 'x-');

      counter.reset();
      final second = await store.page(token, offset: 100, limit: 100);
      final intentSql = _intentReads(counter);

      final top = [
        for (var k = 0; k < 300; k++)
          if (k % 10 != 9) k.toString().padLeft(6, '0'),
      ];
      expect([for (final r in second) r.itemUuid], top.sublist(100, 200));
      expect(intentSql, hasLength(1));
      final details = await planOf(intentSql.single, [token]);
      expect(
        details.any((d) => d.contains('idx_upload_intents_order')),
        isTrue,
        reason: 'read through the order index:\n$details',
      );
      expect(
        details.where((d) => d.contains('TEMP B-TREE')),
        isEmpty,
        reason: 'the index is the order:\n$details',
      );
    });

    test('another sign-in\'s rows are never returned or counted', () async {
      await insertRows('another-sign-in', 20, prefix: 'x-');
      expect(await store.page(token, offset: 0, limit: 100), isEmpty);
      expect(await rowCount(), 0);
      await insertRows(token, 10);
      expect([
        for (final r in await store.page(token, offset: 0, limit: 100))
          r.itemUuid,
      ], isNot(contains(startsWith('x-'))));
      expect(await rowCount(), 9);
    });

    test('watchPage emits the page again when a row is added', () async {
      await insertRows(token, 3);
      final seen = <List<String>>[];
      final sub = store
          .watchPage(token, offset: 0, limit: 100)
          .listen((rows) => seen.add([for (final r in rows) r.itemUuid]));
      await pumpEventQueue();
      expect(seen.last, ['000000', '000001', '000002']);
      await store.insertAll(token, [
        _intent('late', 0, batch: 'b-late'),
      ], state: .allocating);
      await pumpEventQueue();
      expect(seen.last, hasLength(4));
      await sub.cancel();
    });

    test('watchPage emits again only when a row of its own page changes, not '
        'for a write to a row on another page', () async {
      await insertRows(token, 150);
      final seen = <List<String>>[];
      final first = Completer<void>();
      final changed = Completer<void>();
      final sub = store.watchPage(token, offset: 0, limit: 50).listen((rows) {
        seen.add([for (final r in rows) '${r.itemUuid}:${r.lastState}']);
        if (!first.isCompleted) first.complete();
        if (rows.any((r) => r.lastState == 'failed') && !changed.isCompleted) {
          changed.complete();
        }
      });
      addTearDown(sub.cancel);
      await first.future;

      // A row at offset 100 changes; the page shows offsets 0 to 49.
      await db.customUpdate(
        "UPDATE upload_intents SET last_state = 'failed' "
        "WHERE item_uuid = '000100'",
        updates: {db.uploadIntents},
      );
      // A row of the page changes after it: the next emission is this one.
      await db.customUpdate(
        "UPDATE upload_intents SET last_state = 'failed' "
        "WHERE item_uuid = '000001'",
        updates: {db.uploadIntents},
      );
      await changed.future;
      expect(
        seen,
        hasLength(2),
        reason: 'the write beyond the page is no emission',
      );
    });

    test(
      'the count is one grouped statement over the index of the list, '
      'reading no row, and 50,000 rows count without a scan of the table',
      () async {
        await insertRows(token, 50000);

        counter.reset();
        final count = await rowCount();
        final intentSql = _intentReads(counter);

        expect(count, 45000);
        expect(intentSql, hasLength(1));
        final details = await planOf(intentSql.single, [token]);
        expect(
          details.any(
            (d) =>
                d.contains('COVERING INDEX idx_upload_intents_order') &&
                d.contains('parent_item_uuid'),
          ),
          isTrue,
          reason: 'counted from the index of the list alone:\n$details',
        );
        expect(
          details.where((d) => d.startsWith('SCAN upload_intents')),
          isEmpty,
          reason: 'no scan of the intents:\n$details',
        );
      },
    );
  });

  group('the reads the run tally needs', () {
    Future<void> put(
      String item,
      String batch, {
      String? run,
      String state = 'allocated',
      String? code,
      String? binding,
    }) => db
        .into(db.uploadIntents)
        .insert(
          UploadIntentsCompanion.insert(
            itemUuid: item,
            batchUuid: batch,
            selectionIndex: 0,
            displayName: '$item.flac',
            lastState: state,
            localBindingId: binding ?? token,
            createdAt: 1,
            updatedAt: 1,
            lastErrorCode: Value(code),
            runId: Value(run),
          ),
        );

    test(
      'selfCancelledCounts counts the run\'s failed rows with the limit or '
      'size refusal, and the size refusals alone, and no other row',
      () async {
        await put(
          'a',
          'b-1',
          run: 'r1',
          state: 'failed',
          code: 'upload_too_large',
        );
        await put(
          'b',
          'b-1',
          run: 'r1',
          state: 'failed',
          code: 'upload_too_large',
        );
        for (final item in ['c', 'c2', 'c3']) {
          await put(
            item,
            'b-1',
            run: 'r1',
            state: 'failed',
            code: 'storage_limit_exceeded',
          );
        }
        await put(
          'd',
          'b-1',
          run: 'r1',
          state: 'failed',
          code: 'validation_failed',
        );
        await put('e', 'b-1', run: 'r1', state: 'failed');
        await put(
          'f',
          'b-1',
          run: 'r1',
          state: 'rejected',
          code: 'upload_too_large',
        );
        await put('g', 'b-1', run: 'r1', code: 'upload_too_large');
        await put(
          'h',
          'b-2',
          run: 'r2',
          state: 'failed',
          code: 'upload_too_large',
        );
        await put(
          'i',
          'b-3',
          run: 'r1',
          state: 'failed',
          code: 'upload_too_large',
          binding: 'another-sign-in',
        );
        expect(await store.selfCancelledCounts(token, 'r1'), (
          all: 5,
          failed: 2,
        ));
        expect(await store.selfCancelledCounts(token, 'r2'), (
          all: 1,
          failed: 1,
        ));
        expect(await store.selfCancelledCounts(token, 'r3'), (
          all: 0,
          failed: 0,
        ));
      },
    );

    test('selfCancelledCounts counts a row refused by permission in all and '
        'in the part the tally adds to failed', () async {
      await put(
        'a',
        'b-1',
        run: 'r1',
        state: 'failed',
        code: 'permission_refused',
      );
      expect(await store.selfCancelledCounts(token, 'r1'), (all: 1, failed: 1));
    });

    test('mirrorServerStates keeps a row refused by permission failed with '
        'its code when the server reports it cancelled', () async {
      await put(
        'a',
        'b-1',
        run: 'r1',
        state: 'failed',
        code: 'permission_refused',
      );
      await store.mirrorServerStates(token, [
        UploadItem.fromJson(
          itemJson(
            'a',
            batchUuid: 'b-1',
            state: 'cancelled',
            filename: 'a.flac',
          ),
        ),
      ]);
      final row = await (db.select(
        db.uploadIntents,
      )..where((t) => t.itemUuid.equals('a'))).getSingle();
      expect(row.lastState, 'failed');
      expect(row.lastErrorCode, 'permission_refused');
    });

    test('selfCancelledCounts is one grouped statement served by the run '
        'index', () async {
      await put(
        'a',
        'b-1',
        run: 'r1',
        state: 'failed',
        code: 'upload_too_large',
      );
      counter.reset();
      await store.selfCancelledCounts(token, 'r1');
      final reads = _intentReads(counter);
      expect(reads, hasLength(1));
      expect(reads.single, contains('GROUP BY'));
      final plan = await db
          .customSelect(
            'EXPLAIN QUERY PLAN ${reads.single}',
            variables: [
              Variable<String>(token),
              Variable<String>('r1'),
              Variable<String>('failed'),
              Variable<String>('storage_limit_exceeded'),
              Variable<String>('upload_too_large'),
              Variable<String>('permission_refused'),
            ],
          )
          .get();
      final details = [for (final r in plan) r.read<String>('detail')];
      expect(
        details.any((d) => d.contains('idx_upload_intents_run')),
        isTrue,
        reason: 'read through the run index:\n$details',
      );
    });

    test('batchRuns maps each given batch to its run, a batch of adopted '
        'rows to null, and leaves out a batch with no row here', () async {
      await put('a', 'b-1', run: 'r1');
      await put('b', 'b-1', run: 'r1');
      await put('c', 'b-2', run: 'r2');
      await put('d', 'b-3');
      await put('e', 'b-4', run: 'r4');
      await put('f', 'b-5', run: 'r5', binding: 'another-sign-in');
      await put('g', 'b-6', run: 'r6');
      final runs = await store.batchRuns(token, {
        'b-1',
        'b-2',
        'b-3',
        'b-5',
        'b-7',
      });
      expect(runs, {'b-1': 'r1', 'b-2': 'r2', 'b-3': null});
    });

    test('batchRuns reads nothing for an empty set, and one row per batch '
        'for many intents', () async {
      expect(await store.batchRuns(token, const {}), isEmpty);
      for (var i = 0; i < 20; i++) {
        await put('x$i', 'b-1', run: 'r1');
      }
      counter.reset();
      expect(await store.batchRuns(token, {'b-1'}), {'b-1': 'r1'});
      final intentSql = _intentReads(counter);
      expect(intentSql, hasLength(1));
      await store.batchRuns(token, const {});
      expect(_intentReads(counter), hasLength(1));
    });
  });

  group('findWaitingByDigest', () {
    const sha = 'cd';
    final digest = sha * 32;

    Future<void> put(
      String item, {
      String state = 'allocated',
      String? digestOf,
      int length = 100,
      int createdAt = 1,
      String? run,
      String? binding,
    }) => db
        .into(db.uploadIntents)
        .insert(
          UploadIntentsCompanion.insert(
            itemUuid: item,
            batchUuid: 'b-1',
            selectionIndex: 0,
            displayName: '$item.flac',
            lastState: state,
            localBindingId: binding ?? token,
            createdAt: createdAt,
            updatedAt: createdAt,
            expectedSha256: Value(digestOf ?? digest),
            expectedLength: Value(length),
            runId: Value(run),
          ),
        );

    Future<String?> find({int length = 100, String? bindingToken}) async =>
        (await store.findWaitingByDigest(
          bindingToken ?? token,
          sha256: digest,
          length: length,
        ))?.itemUuid;

    test('answers an intent that still waits for bytes', () async {
      for (final state in ['needs_reselect', 'allocated', 'transferring']) {
        await db.customStatement('DELETE FROM upload_intents');
        await put('i-$state', state: state);
        expect(await find(), 'i-$state', reason: state);
      }
    });

    test('answers none in any other state', () async {
      var n = 0;
      for (final state in [
        'allocating',
        'source_changed',
        'rejected',
        'cancelling',
        'review_submitted',
        'on_other_device',
        'receiving',
        'imported',
        'duplicate',
        'cancelled',
        'expired',
        'failed',
      ]) {
        await put('i-${n++}', state: state);
      }
      expect(await find(), isNull);
    });

    test('answers none of another length, digest or binding', () async {
      await put('i-1');
      expect(await find(length: 101), isNull);
      expect(await find(bindingToken: 'another-sign-in'), isNull);
      expect(
        await store.findWaitingByDigest(token, sha256: 'ef' * 32, length: 100),
        isNull,
      );
      await db.customStatement(
        "UPDATE upload_intents SET local_binding_id = 'x'",
      );
      expect(await find(), isNull);
    });

    test('takes the newest of two', () async {
      await put('old', createdAt: 1);
      await put('new', createdAt: 5);
      await put('middle', createdAt: 3);
      expect(await find(), 'new');
    });

    test('answers none of a row of a run waiting for its folder', () async {
      final runs = UploadRunStore(db: db, binding: binding, clock: clock);
      final waiting = await runs.create(
        token,
        kind: 'folder',
        label: 'Music',
        autoImport: false,
        filesFound: 1,
      );
      final other = await runs.create(
        token,
        kind: 'folder',
        label: 'Other',
        autoImport: false,
        filesFound: 1,
      );
      await runs.update(token, waiting.runId, state: 'needs_folder');
      await put('in-waiting-run', createdAt: 9, run: waiting.runId);
      await put('in-other-run', createdAt: 2, run: other.runId);
      expect(await find(), 'in-other-run');
      await put('no-run', createdAt: 1);
      await db.customStatement(
        "DELETE FROM upload_intents WHERE item_uuid = 'in-other-run'",
      );
      expect(await find(), 'no-run');
    });
  });

  group('findInRunByPath', () {
    Future<void> put(String item, String run, {String? binding}) => db
        .into(db.uploadIntents)
        .insert(
          UploadIntentsCompanion.insert(
            itemUuid: item,
            batchUuid: 'b-1',
            selectionIndex: 0,
            displayName: 'a.flac',
            lastState: 'allocating',
            localBindingId: binding ?? token,
            createdAt: 1,
            updatedAt: 1,
            sourcePath: const Value('/music/a.flac'),
            runId: Value(run),
          ),
        );

    test('answers the run\'s row of that path, not another run\'s nor '
        'another binding\'s', () async {
      await put('in-other-run', 'run-2');
      await put('in-other-binding', 'run-1', binding: 'another-sign-in');
      expect(
        await store.findInRunByPath(token, 'run-1', '/music/a.flac'),
        isNull,
      );

      await put('in-run', 'run-1');
      expect(
        (await store.findInRunByPath(
          token,
          'run-1',
          '/music/a.flac',
        ))?.itemUuid,
        'in-run',
      );
      expect(
        (await store.findInRunByPath(
          token,
          'run-2',
          '/music/a.flac',
        ))?.itemUuid,
        'in-other-run',
      );
      expect(
        await store.findInRunByPath(token, 'run-1', '/music/b.flac'),
        isNull,
      );
      expect(
        (await store.findInRunByPath(
          'another-sign-in',
          'run-1',
          '/music/a.flac',
        ))?.itemUuid,
        'in-other-binding',
      );
    });
  });

  group('a listed archive that failed', () {
    Future<void> failedRow(String item, String code, bool? retryable) => db
        .into(db.uploadIntents)
        .insert(
          UploadIntentsCompanion.insert(
            itemUuid: item,
            batchUuid: 'b-1',
            selectionIndex: 0,
            displayName: 'a.zip',
            lastState: 'failed',
            localBindingId: token,
            createdAt: 1,
            updatedAt: 1,
            lastErrorCode: Value(code),
            lastErrorRetryable: Value(retryable),
          ),
        );

    UploadItem listedFailed(String item, String code) => UploadItem.fromJson({
      ...itemJson(item, state: 'failed', filename: 'a.zip'),
      'error': {'code': code, 'retryable': true},
    });

    test('a row whose Retry the server refused for held children keeps no '
        'Retry when its batch is listed again', () async {
      await failedRow('i-1', 'upload_archive_children_held', false);

      await store.mirrorServerStates(token, [
        listedFailed('i-1', 'upload_archive_children_held'),
      ]);

      expect((await store.find(token, 'i-1'))?.lastErrorRetryable, isFalse);
    });

    test('a failed row with the same code takes the server\'s flag', () async {
      await failedRow('i-2', 'upload_failed', false);

      await store.mirrorServerStates(token, [
        listedFailed('i-2', 'upload_failed'),
      ]);

      expect((await store.find(token, 'i-2'))?.lastErrorRetryable, isTrue);
    });
  });

  test('the read of every row of a sign-in is marked for tests only, so the '
      'analyzer refuses a product caller', () {
    final source = File(
      'lib/services/uploads/upload_intent_store.dart',
    ).readAsStringSync();
    final declaration = RegExp(
      r'(@visibleForTesting\s+)?Future<List<UploadIntentRecord>> forBinding\(',
    ).firstMatch(source);
    expect(declaration, isNotNull);
    expect(declaration!.group(1), isNotNull);
  });

  group('what a log-out would drop', () {
    Future<void> put(
      String item,
      String state, {
      String? sha,
      String? parent,
      String? draft,
      String? binding,
    }) => db
        .into(db.uploadIntents)
        .insert(
          UploadIntentsCompanion.insert(
            itemUuid: item,
            batchUuid: 'b-1',
            selectionIndex: 0,
            displayName: '$item.flac',
            lastState: state,
            localBindingId: binding ?? token,
            createdAt: 1,
            updatedAt: 1,
            expectedSha256: Value(sha),
            parentItemUuid: Value(parent),
            draftJson: Value(draft),
          ),
        );

    test('the four counts come from one aggregate and a read of the drafts '
        'alone, never from every column of every row', () async {
      await put('unsent', 'allocated', sha: 'aa');
      await put(
        'unsent-other-sign-in',
        'transferring',
        sha: 'bb',
        binding: 'an-earlier-sign-in',
      );
      await put('adopted-unsent', 'allocated');
      await put('child-unsent', 'allocated', sha: 'cc', parent: 'zip');
      await put('sent', 'imported', sha: 'dd');
      await put('submitted', 'review_submitted');
      await put('cancelling', 'cancelling');
      await put(
        'typed',
        'review_ready',
        draft: '{"v":1,"edits":{"title":"x"}}',
      );
      await put(
        'typed-conflict',
        'duplicate_conflict',
        draft: '{"v":1,"edits":{"title":"y"}}',
      );
      await put('empty-object', 'review_ready', draft: '{}');
      await put('no-edits', 'review_ready', draft: '{"v":1,"edits":{}}');
      await put('not-json', 'review_ready', draft: 'not json');
      await put('no-draft', 'review_ready');
      await put(
        'draft-of-a-failed-row',
        'failed',
        draft: '{"v":1,"edits":{"title":"z"}}',
      );
      counter.reset();

      final counts = await UploadLossReporter(
        intents: store,
        binding: binding,
      ).counts();

      expect(counts!.unsent, 2);
      expect(counts.reviewDrafts, 2);
      expect(counts.unsentReviews, 1);
      expect(counts.unsentCancels, 1);
      // A read of whole rows is `SELECT *`; the aggregate and the draft read
      // name only what they count.
      expect(
        _intentReads(counter).where((sql) => sql.contains('SELECT *')),
        isEmpty,
      );
    });
  });

  group('a run with more files than one statement should bind', () {
    // The app ships its own SQLite, whose limit is 32,766 variables in one
    // statement; the test host's library allows far more, so the bound is
    // checked on the statements themselves. A write may bind at most 500
    // item ids plus a few other values: at most twelve written columns, the
    // binding and the states a row may be in, so 20 more.
    const files = 1200;
    const maxVariables = 500 + 20;
    late AppDatabase bigDb;
    late _WriteRecorder writes;
    late UploadIntentStore bigStore;
    late String bigToken;

    setUp(() async {
      writes = _WriteRecorder();
      bigDb = testDatabase(interceptor: writes);
      bigToken = await seedTestBinding(bigDb, reconciled: true);
      bigStore = UploadIntentStore(
        db: bigDb,
        binding: ServerBindingRepository(bigDb),
        clock: clock,
      );
    });

    /// [count] intents of one run in [state], spread over batches of 500
    /// with no allocation record; their ids in order.
    Future<List<String>> seedRun(
      String prefix,
      String state, {
      int count = files,
    }) async {
      final ids = <String>[];
      for (var start = 0; start < count; start += 500) {
        await bigDb.batch((b) {
          for (var k = start; k < start + 500 && k < count; k++) {
            ids.add('$prefix-$k');
            b.insert(
              bigDb.uploadIntents,
              UploadIntentsCompanion.insert(
                itemUuid: '$prefix-$k',
                batchUuid: 'big-batch-${start ~/ 500}',
                selectionIndex: k,
                displayName: 'f$k.flac',
                lastState: state,
                localBindingId: bigToken,
                createdAt: 1,
                updatedAt: 1,
                runId: const Value('big-run'),
              ),
            );
          }
        });
      }
      return ids;
    }

    Future<int> runRows({String? state}) async =>
        (await bigDb
                .customSelect(
                  "SELECT COUNT(*) AS n FROM upload_intents "
                  "WHERE run_id = 'big-run'"
                  "${state == null ? '' : " AND last_state = '$state'"}",
                )
                .getSingle())
            .read<int>('n');

    test('dropping its never-allocated files deletes each one and ends each '
        'cancelled one, no statement binding more than 500 ids', () async {
      await seedRun('wait', 'allocating');
      await seedRun('stop', 'cancelling');
      writes.reset();

      expect(await bigStore.dropUnallocated(bigToken, 'big-run'), files);

      expect(await runRows(state: 'allocating'), 0);
      expect(await runRows(state: 'cancelled'), files);
      expect(await runRows(), files);
      expect(writes.statements, isNotEmpty);
      for (final w in writes.statements) {
        expect(
          w.args.length,
          lessThanOrEqualTo(maxVariables),
          reason: w.sql.substring(0, 40),
        );
      }
    });

    test('an update of all its files writes every row, no statement binding '
        'more than 500 ids', () async {
      final ids = await seedRun('wait', 'allocating');
      writes.reset();

      await bigStore.update(bigToken, ids, lastState: Value('cancelled'));

      expect(await runRows(state: 'cancelled'), files);
      expect(writes.statements, isNotEmpty);
      for (final w in writes.statements) {
        expect(
          w.args.length,
          lessThanOrEqualTo(maxVariables),
          reason: w.sql.substring(0, 40),
        );
      }
    });
  });
}

/// Keeps every UPDATE and DELETE that reaches SQLite, with its arguments.
class _WriteRecorder extends QueryInterceptor {
  final List<({String sql, List<Object?> args})> statements = [];

  void reset() => statements.clear();

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    statements.add((sql: statement, args: List<Object?>.of(args)));
    return super.runUpdate(executor, statement, args);
  }

  @override
  Future<int> runDelete(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    statements.add((sql: statement, args: List<Object?>.of(args)));
    return super.runDelete(executor, statement, args);
  }
}
