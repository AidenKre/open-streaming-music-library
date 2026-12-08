// A run whose allocation is refused for the storage limit: its intents are
// deleted (counted, not kept as rows), the run goes to `stopped_at_limit`,
// nothing more of it is prepared or allocated, the batches already allocated
// are still sent, the stored batches not yet allocated are deleted (the server
// never had them), and `not_sent_limit` counts the files that were not
// uploaded.
import 'dart:async';

import 'package:drift/drift.dart'
    show QueryExecutor, QueryInterceptor, TableUpdateQuery, Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';
import 'package:frontend/services/uploads/uploads_overview.dart'
    show UploadRunSummary;

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';

NewUploadIntent _new(String uuid, String batch, int index, String? runId) =>
    NewUploadIntent(
      itemUuid: uuid,
      batchUuid: batch,
      selectionIndex: index,
      displayName: '$uuid.flac',
      runId: runId,
      descriptor: UploadSourceDescriptor(
        path: '/nowhere/$uuid.flac',
        length: 3,
        sha256:
            'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
        mtimeMs: null,
      ),
    );

/// Waits for [what] to happen, and fails the test naming it if it does not
/// within a bounded time.
Future<T> _within<T>(Future<T> what, String description) => what.timeout(
  const Duration(seconds: 10),
  onTimeout: () => fail('$description did not happen within 10 seconds'),
);

/// A file whose reading waits on a gate the test holds, and that records
/// every file opened for reading. [reached] completes when the file's
/// reading is first asked for.
class _HeldSource extends FileUploadSource {
  _HeldSource(this.from, this.opened, this.gate, [this.reached])
    : super(
        path: from.path,
        displayName: from.displayName,
        length: from.length,
        mtimeMs: from.mtimeMs,
      );

  final FileUploadSource from;
  final List<String> opened;
  final Future<void>? gate;
  final Completer<void>? reached;

  @override
  Stream<List<int>> openRead() async* {
    opened.add(displayName);
    if (reached != null && !reached!.isCompleted) reached!.complete();
    if (gate != null) await gate;
    yield* from.openRead();
  }

  @override
  Future<bool> unchangedSinceSelected() => from.unchangedSinceSelected();
}

/// Orders the run's statements: holds the next read of a run's files until
/// the refused files are written as `rejected`, and can make the write of a
/// run's stop at the limit fail.
class _LimitOrder extends QueryInterceptor {
  /// Holds the next read of a run's files.
  bool holdRunRead = false;

  /// Makes the next write of `stopped_at_limit` fail, once.
  bool failStop = false;

  /// Completes when the held read is reached.
  final runReadReached = Completer<void>();
  Completer<void>? _held;

  static bool _isRunRead(String statement) =>
      statement.trimLeft().toUpperCase().startsWith('SELECT') &&
      statement.contains('"upload_intents"') &&
      statement.contains('"run_id" = ?');

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (holdRunRead && _isRunRead(statement)) {
      holdRunRead = false;
      final release = _held = Completer<void>();
      runReadReached.complete();
      await release.future;
    }
    return executor.runSelect(statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (failStop &&
        statement.contains('"upload_runs"') &&
        args.contains(UploadRunState.stoppedAtLimit)) {
      failStop = false;
      throw StateError('the write failed');
    }
    final changed = await executor.runUpdate(statement, args);
    if (statement.contains('"upload_intents"') &&
        args.contains(UploadIntentState.rejected)) {
      final held = _held;
      _held = null;
      held?.complete();
    }
    return changed;
  }
}

void main() {
  late UploadHarness h;

  setUp(() async {
    h = await UploadHarness.create();
    h.feature = const AdvertisedFeature(
      UploadsFeature(
        version: 1,
        limits: UploadLimits(maxFilesPerBatch: 2, receivesPerDevice: 2),
      ),
      fromCache: false,
    );
  });
  tearDown(() => h.dispose());

  group('the third batch of a run is refused for the storage limit', () {
    late List<String> names;
    late Completer<void> release;

    setUp(() async {
      var allocations = 0;
      release = Completer<void>();
      final accept = h.api.onAllocate;
      h.api.onAllocate = (body) async {
        await release.future;
        if (++allocations == 3) {
          throw apiError(413, 'storage_limit_exceeded', retryable: false);
        }
        return accept(body);
      };
      await h.verify();
      // Eight files: four batches of 2.
      names = [for (var i = 0; i < 8; i++) 'f$i.flac'];
      final result = await h.manager.addFiles([
        for (var i = 0; i < 8; i++) await h.file(names[i], 'content $i'),
      ]);
      expect(result.batchUuids, hasLength(4));
      // The run was told of 11 files: three were not prepared when the
      // refusal came.
      final run = (await h.runs.forBinding(h.token)).single;
      await h.runs.update(h.token, run.runId, filesFound: const Value(11));
      release.complete();
      await h.pump();
    });

    test('its intents are not kept as rows that need attention, they are '
        'counted once, and the run is stopped at the limit', () async {
      final rows = await h.intents();
      final rejected = [
        for (final r in rows)
          if (r['last_state'] == UploadIntentState.rejected) r,
      ];
      expect(rejected, isEmpty);
      final allocations = [
        for (final r in await h.submissions())
          if (r['kind'] == 'upload_allocation') r['state'],
      ];
      expect(allocations, isNot(contains('rejected')));
      final run = (await h.runs.forBinding(h.token)).single;
      expect(run.state, UploadRunState.stoppedAtLimit);
      // 2 refused + 2 dropped + (11 found - 8 prepared): the refused files
      // once.
      expect(run.notSentLimit, 2 + 2 + 3);
    });

    test('nothing more is allocated', () async {
      expect(h.api.allocations, hasLength(3));
      h.timers.fire();
      h.manager.request('again');
      await h.pump();
      expect(h.api.allocations, hasLength(3));
    });

    test('the two allocated batches are still sent', () async {
      // Two of the four are on the wire already.
      final allocated = {
        for (final r in await h.intents())
          if (r['last_state'] != UploadIntentState.rejected)
            r['item_uuid'] as String,
      };
      expect(allocated, hasLength(4));
      while (h.api.openPuts.isNotEmpty) {
        h.api.openPuts.first.complete();
        await h.pump();
      }
      expect({for (final p in h.api.puts) p.itemUuid}, allocated);
    });

    test('the unallocated batches are gone: their intents and prepared '
        'records', () async {
      final rows = await h.intents();
      // 2 + 2 allocated; the refused batch's files are counted, not kept;
      // the fourth batch was stored and never allocated.
      expect(rows, hasLength(4));
      final batches = {for (final r in rows) r['batch_uuid'] as String};
      expect(batches, hasLength(2));
      final records = [
        for (final r in await h.submissions())
          if (r['kind'] == 'upload_allocation') r,
      ];
      expect(records, hasLength(2));
      expect({for (final r in records) r['operation_uuid']}, batches);
    });

    test('not_sent_limit is the refused batch, the stored batches not '
        'allocated and the files not prepared', () async {
      final run = (await h.runs.forBinding(h.token)).single;
      // 2 refused + 2 dropped + (11 found - 8 prepared).
      expect(run.notSentLimit, 2 + 2 + 3);
    });

    test('a later run over the same files queues them again', () async {
      final kept = {
        for (final i in await h.store.forBinding(h.token)) i.displayName,
      };
      final dropped = names.where((n) => !kept.contains(n)).toList();
      // The refused batch's two files and the stored batch's two.
      expect(dropped, hasLength(4));

      final first = (await h.runs.forBinding(h.token)).single;
      h.api.onAllocate = FakeUploadsApi().onAllocate;
      await h.manager.addFiles([
        for (var i = 0; i < 8; i++) await h.file(names[i], 'content $i'),
      ]);
      await h.pump();

      final second = (await h.runs.forBinding(
        h.token,
      )).firstWhere((r) => r.runId != first.runId);
      final queued = {
        for (final i in await h.store.forBinding(h.token))
          if (i.runId == second.runId) i.displayName,
      };
      expect(queued, containsAll(dropped));
    });
  });

  test(
    'a refusal that arrives while later files are being hashed ends the '
    'preparation: no further file is read and no further batch is stored',
    () async {
      final refusal = Completer<void>();
      final hold = Completer<void>();
      final opened = <String>[];
      final allocationAsked = Completer<void>();
      final thirdFileReached = Completer<void>();
      var allocations = 0;
      h.api.onAllocate = (body) async {
        allocations++;
        if (!allocationAsked.isCompleted) allocationAsked.complete();
        await refusal.future;
        throw apiError(413, 'storage_limit_exceeded', retryable: false);
      };
      await h.verify();
      // Eight files, batches of 2: the third file's reading is held.
      final sources = <FileUploadSource>[];
      for (var i = 0; i < 8; i++) {
        sources.add(
          _HeldSource(
            await h.file('f$i.flac', 'content $i'),
            opened,
            i == 2 ? hold.future : null,
            i == 2 ? thirdFileReached : null,
          ),
        );
      }
      final adding = h.manager.addFiles(sources);

      // The run's rows are written through the database, whose table updates
      // the test listens to from before the refusal is let through.
      final stopped = h.db
          .tableUpdates(TableUpdateQuery.onTableName('upload_runs'))
          .asyncMap((_) => h.runs.forBinding(h.token))
          .firstWhere(
            (runs) =>
                runs.isNotEmpty &&
                runs.single.state == UploadRunState.stoppedAtLimit,
          );

      // The first batch is allocated and waits for its answer while the
      // preparation is inside the third file.
      await _within(allocationAsked.future, 'the first batch being allocated');
      await _within(thirdFileReached.future, 'the third file being read');
      refusal.complete();
      // The run stops while the third file is still held: the refusal itself
      // ends the preparation.
      await _within(
        stopped,
        'the run going to stopped_at_limit while the third file is held',
      );
      hold.complete();
      final result = await _within(adding, 'the preparation ending');
      await h.pump();

      expect(opened, ['f0.flac', 'f1.flac', 'f2.flac']);
      expect(result.batchUuids, hasLength(1));
      final rows = await h.intents();
      // The one batch stored was refused: its files are counted, not kept.
      expect(rows, isEmpty);
      expect(allocations, 1);
      final run = (await h.runs.forBinding(h.token)).single;
      expect(run.state, UploadRunState.stoppedAtLimit);
    },
  );

  test('a second batch of the run refused for the limit after the stop adds '
      'its files to the count and leaves the state as it is', () async {
    h.api.onAllocate = (body) async =>
        throw apiError(413, 'storage_limit_exceeded', retryable: false);
    await h.verify();
    // Both batches were stored while offline and were sent before (their
    // answers were lost), so a pass asks for both.
    h.offline = true;
    final result = await h.manager.addFiles([
      for (var i = 0; i < 4; i++) await h.file('g$i.flac', 'content $i'),
    ]);
    await h.pump();
    expect(result.batchUuids, hasLength(2));
    expect(h.api.allocations, isEmpty);
    await h.db.customStatement(
      "UPDATE durable_submissions SET state = 'ambiguous' "
      "WHERE kind = 'upload_allocation'",
    );

    h.offline = false;
    h.timers.fire();
    h.manager.request('again');
    await h.pump();

    expect(h.api.allocations, hasLength(2));
    final rows = await h.intents();
    expect(rows, isEmpty, reason: 'both refused batches are counted, not kept');
    final run = (await h.runs.forBinding(h.token)).single;
    expect(run.state, UploadRunState.stoppedAtLimit);
    expect(run.notSentLimit, 4, reason: 'the files of both refused batches');
  });

  test('the first add reads an unknown count as 0, and adds go on from '
      'there', () async {
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.files,
      label: 'Selected files',
      autoImport: false,
    );
    expect(run.notSentLimit, isNull);

    await h.runs.addNotSentLimit(h.token, run.runId, 4);
    expect((await h.runs.find(h.token, run.runId))!.notSentLimit, 4);
    await h.runs.addNotSentLimit(h.token, run.runId, 0);
    expect((await h.runs.find(h.token, run.runId))!.notSentLimit, 4);
    await h.runs.addNotSentLimit(h.token, run.runId, 3);
    expect((await h.runs.find(h.token, run.runId))!.notSentLimit, 7);
  });

  test('a stale binding adds nothing to the count and drops nothing', () async {
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.files,
      label: 'Selected files',
      autoImport: false,
    );
    await h.store.insertAll(h.token, [
      _new('a', 'b-1', 0, run.runId),
    ], state: UploadIntentState.allocating);
    await h.binding.rotate();

    await expectLater(
      h.runs.addNotSentLimit(h.token, run.runId, 2),
      throwsA(isA<BindingFencedException>()),
    );
    await expectLater(
      h.store.dropUnallocated(h.token, run.runId),
      throwsA(isA<BindingFencedException>()),
    );
    expect(await h.intents(), hasLength(1));
  });

  test('selfCancelledCounts counts the run\'s failed rows with the limit or '
      'size refusal and no other row', () async {
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.files,
      label: 'Selected files',
      autoImport: false,
    );
    final other = await h.runs.create(
      h.token,
      kind: UploadRunKind.files,
      label: 'Selected files',
      autoImport: false,
    );
    await h.store.insertAll(h.token, [
      for (var i = 0; i < 6; i++) _new('i$i', 'b-1', i, run.runId),
      _new('o0', 'b-2', 0, other.runId),
    ], state: UploadIntentState.allocated);
    Future<void> set(String uuid, String state, String? code) => h.store.update(
      h.token,
      [uuid],
      lastState: Value(state),
      lastErrorCode: Value(code),
    );
    await set('i0', ServerItemState.failed, 'storage_limit_exceeded');
    await set('i1', ServerItemState.failed, 'upload_too_large');
    await set('i2', ServerItemState.failed, 'validation_failed');
    await set('i3', ServerItemState.failed, null);
    await set('i4', UploadIntentState.rejected, 'storage_limit_exceeded');
    // i5 is still allocated, with no error.
    await set('o0', ServerItemState.failed, 'storage_limit_exceeded');

    expect((await h.store.selfCancelledCounts(h.token, run.runId)).all, 2);
    expect((await h.store.selfCancelledCounts(h.token, other.runId)).all, 1);
  });

  test('dropUnallocated leaves a batch the server may have seen', () async {
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.files,
      label: 'Selected files',
      autoImport: false,
    );
    await h.store.insertAll(h.token, [
      _new('a', 'b-1', 0, run.runId),
      _new('b', 'b-2', 0, run.runId),
    ], state: UploadIntentState.allocating);
    // b-1 was sent (its answer was lost); b-2 was only prepared.
    final submissions = DurableSubmission(
      db: h.db,
      binding: h.binding,
      clock: h.clock,
    );
    for (final b in ['b-1', 'b-2']) {
      await submissions.prepare(
        kind: 'upload_allocation',
        operationUuid: b,
        frozenBodyJson: '{}',
        bindingToken: h.token,
      );
    }
    await h.db.customStatement(
      "UPDATE durable_submissions SET state = 'ambiguous' "
      "WHERE operation_uuid = 'b-1'",
    );

    expect(await h.store.dropUnallocated(h.token, run.runId), 1);
    expect((await h.intents()).single['item_uuid'], 'a');
    expect((await h.submissions()).single['operation_uuid'], 'b-1');
  });

  test('a file cancelled before its batch was sent ends cancelled at the '
      'limit, and a new manager sends on', () async {
    var allocations = 0;
    final release = Completer<void>();
    final accept = h.api.onAllocate;
    h.api.onAllocate = (body) async {
      await release.future;
      if (++allocations == 3) {
        throw apiError(413, 'storage_limit_exceeded', retryable: false);
      }
      return accept(body);
    };
    await h.verify();
    // Eight files: four batches of 2; the third is refused.
    final result = await h.manager.addFiles([
      for (var i = 0; i < 8; i++) await h.file('f$i.flac', 'content $i'),
    ]);
    expect(result.batchUuids, hasLength(4));
    // The pass allocates the batches in the store's order: the last row's
    // batch is the fourth, never sent.
    final last = (await h.store.forBinding(h.token)).last;
    final stored = last.batchUuid;
    final cancelled = last.itemUuid;
    // The person cancels a file of the last batch before its turn.
    await h.manager.cancel(cancelled);
    release.complete();
    await h.pump();

    final run = (await h.runs.forBinding(h.token)).single;
    expect(run.state, UploadRunState.stoppedAtLimit);
    expect((await h.states())[cancelled], ServerItemState.cancelled);
    expect([
      for (final r in await h.submissions()) r['operation_uuid'],
    ], isNot(contains(stored)));
    // 2 refused + 1 dropped; the cancelled file is not counted.
    expect(run.notSentLimit, 2 + 1);

    // The app starts again: its first pass reaches the transfers.
    await h.manager.quiesce();
    final api = FakeUploadsApi(gate: h.gate.gate);
    h.api = api;
    h.manager = h.build();
    h.manager.start();
    await h.pump();

    expect((await h.states())[cancelled], ServerItemState.cancelled);
    expect(api.allocations, isEmpty);
    expect(api.puts, isNotEmpty);
  });

  test('a stored batch whose allocation record holds another body is '
      'rejected, and the pass goes on to the next batch', () async {
    final run = await h.runs.create(
      h.token,
      kind: UploadRunKind.files,
      label: 'Selected files',
      autoImport: false,
    );
    await h.store.insertAll(h.token, [
      _new('a', 'b-1', 0, run.runId),
      _new('b', 'b-2', 0, run.runId),
    ], state: UploadIntentState.allocating);
    // b-1's prepared record froze a body its rows no longer build.
    await DurableSubmission(
      db: h.db,
      binding: h.binding,
      clock: h.clock,
    ).prepare(
      kind: 'upload_allocation',
      operationUuid: 'b-1',
      frozenBodyJson: '{}',
      bindingToken: h.token,
    );
    await h.verify();
    h.manager.request('again');
    await h.pump();

    final states = await h.states();
    expect(states['a'], UploadIntentState.rejected);
    expect(h.api.allocations, hasLength(1));
    expect(states['b'], isNot(UploadIntentState.allocating));
  });

  group('a refusal for the storage limit while the preparation ends', () {
    late _LimitOrder order;
    late UploadHarness lh;
    late Completer<void> refusal;
    late Completer<void> asked;

    setUp(() async {
      order = _LimitOrder();
      lh = await UploadHarness.create(interceptor: order);
      lh.feature = const AdvertisedFeature(
        UploadsFeature(
          version: 1,
          limits: UploadLimits(maxFilesPerBatch: 2, receivesPerDevice: 2),
        ),
        fromCache: false,
      );
      refusal = Completer<void>();
      asked = Completer<void>();
      lh.api.onAllocate = (body) async {
        if (!asked.isCompleted) asked.complete();
        await refusal.future;
        throw apiError(413, 'storage_limit_exceeded', retryable: false);
      };
      await lh.verify();
    });
    tearDown(() => lh.dispose());

    test('a preparation that ends while the refused files are written leaves '
        'the run stopped at the limit, with the limit line', () async {
      order.holdRunRead = true;
      final adding = lh.manager.addFiles([
        await lh.file('f0.flac', 'content 0'),
        await lh.file('f1.flac', 'content 1'),
      ]);
      // The run's one batch waits for its answer, and the preparation has
      // ended: its read of the run's files waits until the refused files
      // are written.
      await _within(asked.future, 'the batch being allocated');
      await _within(
        order.runReadReached.future,
        'the ended preparation reading the run\'s files',
      );
      refusal.complete();
      await _within(adding, 'the preparation ending');
      await lh.pump();

      final run = (await lh.runs.forBinding(lh.token)).single;
      expect(run.state, UploadRunState.stoppedAtLimit);
      expect(run.notSentLimit, 2);
      expect(
        runLine(UploadRunSummary(run, const {}), connected: true),
        'Not uploaded, over your storage limit: 2 files',
      );
    });

    test('a stop at the limit whose write fails once is made by the next '
        'pass, with every file counted', () async {
      order.failStop = true;
      final hold = Completer<void>();
      final thirdFileReached = Completer<void>();
      final opened = <String>[];
      final adding = lh.manager.addFiles([
        await lh.file('f0.flac', 'content 0'),
        await lh.file('f1.flac', 'content 1'),
        _HeldSource(
          await lh.file('f2.flac', 'content 2'),
          opened,
          hold.future,
          thirdFileReached,
        ),
      ]);
      // The first batch is refused while the preparation is inside the
      // third file; the stop ends the preparation, and its write fails.
      await _within(asked.future, 'the batch being allocated');
      await _within(thirdFileReached.future, 'the third file being read');
      refusal.complete();
      await _within(adding, 'the preparation ending');
      await lh.pump();
      hold.complete();

      // The stop did not commit: the refused files are still unfinished, so
      // the run is sending, not left preparing and not read as done.
      var run = (await lh.runs.forBinding(lh.token)).single;
      expect(run.state, UploadRunState.sending);
      final refused = await lh.store.forRun(lh.token, run.runId);
      expect(refused.map((i) => i.lastState), [
        UploadIntentState.allocating,
        UploadIntentState.allocating,
      ]);

      // The next pass replays the stored refusal and makes the stop. The
      // failed pass set a backoff; this pass is asked for past it.
      lh.manager.request('again', bypassBackoff: true);
      await lh.pump();

      run = (await lh.runs.forBinding(lh.token)).single;
      expect(run.state, UploadRunState.stoppedAtLimit);
      expect(run.notSentLimit, 3);
      expect(
        runLine(UploadRunSummary(run, const {}), connected: true),
        'Not uploaded, over your storage limit: 3 files',
      );
      expect(lh.api.allocations, hasLength(1));
    });
  });
}
