// Per-file cancel (DELETE: a repeat succeeds; an accepted commit answers 409
// and is never undone). A cancel is recorded at once (`cancelling`), stops the
// file's transfer (its slot goes to the next file), and the DELETE is sent by
// the runner behind the verified gate (user actions go through the runner). A
// file not yet allocated is cancelled once the server knows it.
import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show QueryExecutor, QueryInterceptor, Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_manager.dart'
    show RetryOutcome;
import 'package:frontend/services/uploads/upload_preparation.dart'
    show PreparationShortcut;
import 'package:frontend/services/uploads/upload_record_pruner.dart';
import 'package:frontend/services/uploads/upload_run_store.dart' show UploadRun;
import 'package:frontend/services/uploads/upload_types.dart'
    show UploadIntentMissing;

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/upload_manager_harness.dart';

void main() {
  late UploadHarness h;

  setUp(() async {
    h = await UploadHarness.create();
    h.feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
      fromCache: false,
    );
  });
  tearDown(() => h.dispose());

  Future<String> state(String item) async => (await h.states())[item]!;

  Future<void> addTwoVerified() async {
    await h.verify();
    await h.manager.addFiles([
      await h.file('a.flac', 'abc'),
      await h.file('b.flac', 'abcd'),
    ]);
    await h.pump();
  }

  test('cancelling an item this device has no record of is refused to the '
      'caller: nothing is sent', () async {
    await addTwoVerified();
    final calls = h.api.calls.length;
    final before = await h.states();
    await expectLater(
      h.manager.cancel('no-such-item'),
      throwsA(isA<UploadIntentMissing>()),
    );
    await h.pump();
    expect(
      h.api.calls.skip(calls).where((c) => c.contains('no-such-item')),
      isEmpty,
    );
    expect(await h.states(), before);
  });

  test('cancelling a transferring file stops its PUT, gives the slot to the '
      'next file and cancels it on the server', () async {
    await addTwoVerified();
    final put = h.api.openPuts.single;
    expect(put.itemUuid, 'u-2');

    await h.manager.cancel('u-2');
    await h.pump();

    expect(put.aborted, isTrue);
    expect(h.api.calls, contains('cancelItem u-2'));
    expect(await state('u-2'), 'cancelled');
    expect([for (final p in h.api.openPuts) p.itemUuid], ['u-3']);
  });

  test('cancelling a file waiting for a slot sends only the DELETE', () async {
    await addTwoVerified();
    await h.manager.cancel('u-3');
    await h.pump();

    expect(h.api.calls, contains('cancelItem u-3'));
    expect(await state('u-3'), 'cancelled');
    h.api.openPuts.single.complete();
    await h.pump();
    expect(h.api.puts.where((p) => p.itemUuid == 'u-3'), isEmpty);
  });

  test('a cancel is recorded at once, even before the gate verifies; '
      'nothing is sent before it', () async {
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.manager.cancel('u-2');
    expect(await state('u-2'), UploadIntentState.cancelling);
    expect(h.api.calls, isEmpty);

    await h.verify();
    expect(h.opened, isEmpty, reason: 'no transfer started');
    // Its batch was never sent and holds no other file: it is ended on the
    // device, never allocated, cancelled or transferred.
    expect(h.api.calls, isNot(contains('allocate u-1')));
    expect(h.api.calls, isNot(contains('cancelItem u-2')));
    expect(h.api.puts, isEmpty);
    expect(await state('u-2'), 'cancelled');
  });

  test('a cancel the server refuses (already validated) shows the '
      "server's state", () async {
    await addTwoVerified();
    h.api.openPuts.single.complete(state: 'validating');
    await h.pump();
    h.api.onCancel = (item) async =>
        throw apiError(409, 'upload_item_not_cancellable', retryable: false);
    h.api.onGetItem = (item) async =>
        UploadItem.fromJson(itemJson(item, state: 'validating'));

    await h.manager.cancel('u-2');
    await h.pump();

    expect(await state('u-2'), 'validating');
  });

  test('a DELETE that gets no answer is sent again by a later pass', () async {
    await addTwoVerified();
    var first = true;
    h.api.onCancel = (item) async {
      if (first) {
        first = false;
        throw NetworkException('lost', attemptsMade: 1);
      }
      return UploadItem.fromJson(itemJson(item, state: 'cancelled'));
    };
    await h.manager.cancel('u-3');
    await h.pump();
    expect(await state('u-3'), UploadIntentState.cancelling);

    h.clock.advance(const Duration(minutes: 1));
    h.timers.fire();
    await h.pump();
    expect(h.api.calls.where((c) => c == 'cancelItem u-3'), hasLength(2));
    expect(await state('u-3'), 'cancelled');
  });

  test('a cancel answer the app cannot read holds back only its own file: '
      'the other files still send', () async {
    await h.verify();
    await h.manager.addFiles([
      await h.file('a.flac', 'abc'),
      await h.file('b.flac', 'abcd'),
      await h.file('c.flac', 'abcde'),
    ]);
    await h.pump();
    final first = h.api.openPuts.single;
    expect(first.itemUuid, 'u-2');
    h.api.onCancel = (item) async => throw const FormatException('unreadable');

    await h.manager.cancel('u-3');
    await h.pump();
    first.complete();
    await h.pump();

    expect(h.api.puts.map((p) => p.itemUuid), contains('u-4'));
    expect(await state('u-3'), UploadIntentState.cancelling);
  });

  test('a file the server never knew (rejected allocation) is cancelled '
      'locally only', () async {
    h.api.onAllocate = (_) async =>
        throw apiError(413, 'upload_limit_exceeded', retryable: false);
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    expect(await state('u-2'), UploadIntentState.rejected);

    await h.manager.cancel('u-2');
    await h.pump();
    expect(await state('u-2'), 'cancelled');
    expect(h.api.calls.where((c) => c.startsWith('cancelItem')), isEmpty);
  });

  test('cancelling during a busy wait is not delayed by it', () async {
    await addTwoVerified();
    h.api.openPuts.single.fail(
      apiError(503, 'upload_slots_busy', retryable: true, retryAfterS: 30),
    );
    await h.pump();

    await h.manager.cancel('u-3');
    await h.pump();
    expect(h.api.calls, contains('cancelItem u-3'));
    // The busy wait still holds the transfers back.
    expect(h.api.puts, hasLength(1));
  });

  test('a cancel of a file whose allocation answer was lost waits for the '
      'allocation to settle before the DELETE', () async {
    var lost = true;
    final allocate = h.api.onAllocate;
    h.api.onAllocate = (body) async {
      if (lost) throw NetworkException('lost', attemptsMade: 1);
      return allocate(body);
    };
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    await h.manager.cancel('u-2');
    await h.pump();
    expect(h.api.calls.where((c) => c.startsWith('cancelItem')), isEmpty);

    lost = false;
    h.clock.advance(const Duration(minutes: 1));
    h.timers.fire();
    await h.pump();
    expect(h.api.calls, containsAllInOrder(['allocate u-1', 'cancelItem u-2']));
    expect(
      h.api.calls.indexOf('cancelItem u-2'),
      greaterThan(h.api.calls.lastIndexOf('allocate u-1')),
    );
    expect(await state('u-2'), 'cancelled');
  });

  // The server cancels a `failed` item (DELETE answers 200 `cancelled`). The
  // Uploads page offers Cancel on it, and that Cancel ends with the item
  // cancelled.
  test('a failed item is cancelled: the server answers 200 cancelled and the '
      'row says so', () async {
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    h.api.openPuts.single.complete(state: 'failed', batchUuid: 'u-1');
    await h.pump();
    expect(await state('u-2'), 'failed');

    expect((await h.overviewRow()).canCancel, isTrue);

    var deletes = 0;
    h.api.onCancel = (item) async {
      deletes++;
      return UploadItem.fromJson(
        itemJson(item, batchUuid: 'u-1', state: 'cancelled'),
      );
    };
    await h.manager.cancel('u-2');
    await h.pump();

    expect(deletes, 1);
    expect(await state('u-2'), 'cancelled');
    final after = await h.overviewRow();
    expect(after.statusText, 'Cancelled');
    expect(after.offersCancel, isFalse);
    expect(after.needsAttention, isFalse);
  });

  group('a batch whose every file was cancelled before it was sent', () {
    late List<String> batchUuids;

    setUp(() async {
      h.feature = const AdvertisedFeature(
        UploadsFeature(
          version: 1,
          limits: UploadLimits(maxFilesPerBatch: 2, receivesPerDevice: 1),
        ),
        fromCache: false,
      );
      // The server is at the storage limit for the first batch only.
      final accept = h.api.onAllocate;
      h.api.onAllocate = (body) async {
        if (body.contains(batchUuids.first)) {
          throw apiError(413, 'storage_limit_exceeded', retryable: false);
        }
        return accept(body);
      };
      await h.verify();
      h.offline = true;
      final result = await h.manager.addFiles([
        for (var i = 0; i < 4; i++) await h.file('f$i.flac', 'content $i'),
      ]);
      await h.pump();
      batchUuids = result.batchUuids;
      expect(batchUuids, hasLength(2));
      expect(h.api.allocations, isEmpty);
      for (final i in await h.store.forBinding(h.token)) {
        if (i.batchUuid == batchUuids.first) await h.manager.cancel(i.itemUuid);
      }
      await h.pump();
    });

    Future<void> online() async {
      h.offline = false;
      h.timers.fire();
      h.manager.request('again');
      await h.pump();
    }

    Future<List<String>> firstBatchStates() async => [
      for (final r in await h.intents())
        if (r['batch_uuid'] == batchUuids.first) r['last_state']! as String,
    ];

    test('is ended on the device: nothing is allocated for it, and the run '
        'and its other stored batch go on', () async {
      final record = [
        for (final r in await h.submissions())
          if (r['operation_uuid'] == batchUuids.first) r['state'],
      ];
      expect(record, ['prepared']);

      await online();

      final settled = [
        for (final r in await h.submissions())
          if (r['operation_uuid'] == batchUuids.first)
            (r['state'], r['error_code']),
      ];
      expect(settled, [('rejected', 'cancelled')]);
      expect(h.api.calls, isNot(contains('allocate ${batchUuids.first}')));
      expect(await firstBatchStates(), [
        ServerItemState.cancelled,
        ServerItemState.cancelled,
      ]);
      expect(h.api.calls.where((c) => c.startsWith('cancelItem')), isEmpty);
      final run = (await h.runs.forBinding(h.token)).single;
      expect(run.state, UploadRunState.sending);
      expect([
        for (final r in await h.intents())
          if (r['batch_uuid'] == batchUuids.last) r['item_uuid'],
      ], hasLength(2));
    });

    test('that may have been sent and is refused at the storage limit leaves '
        "the run's state alone", () async {
      await h.db.customStatement(
        "UPDATE durable_submissions SET state = 'sent' "
        'WHERE operation_uuid = ?',
        [batchUuids.first],
      );

      await online();

      expect(h.api.calls, contains('allocate ${batchUuids.first}'));
      expect(await firstBatchStates(), [
        ServerItemState.cancelled,
        ServerItemState.cancelled,
      ]);
      final run = (await h.runs.forBinding(h.token)).single;
      expect(run.state, UploadRunState.sending);
      expect([
        for (final r in await h.intents())
          if (r['batch_uuid'] == batchUuids.last) r['item_uuid'],
      ], hasLength(2));
    });
  });

  group('a Cancel of an upload before any of its batches was sent', () {
    late List<String> batchUuids;
    late String runId;

    setUp(() async {
      h.feature = const AdvertisedFeature(
        UploadsFeature(
          version: 1,
          limits: UploadLimits(maxFilesPerBatch: 2, receivesPerDevice: 1),
        ),
        fromCache: false,
      );
      await h.verify();
      h.offline = true;
      final result = await h.manager.addFiles([
        for (var i = 0; i < 4; i++) await h.file('f$i.flac', 'content $i'),
      ]);
      await h.pump();
      batchUuids = result.batchUuids;
      expect(batchUuids, hasLength(2));
      expect(h.api.allocations, isEmpty);
      expect(
        [for (final r in await h.submissions()) r['state']],
        ['prepared', 'prepared'],
      );
      runId = (await h.runs.forBinding(h.token)).single.runId;
    });

    Future<List<(Object?, Object?)>> recordOf(String batchUuid) async => [
      for (final r in await h.submissions())
        if (r['operation_uuid'] == batchUuid) (r['state'], r['error_code']),
    ];

    Future<List<String>> batchStates(String batchUuid) async => [
      for (final r in await h.intents())
        if (r['batch_uuid'] == batchUuid) r['last_state']! as String,
    ];

    test('a Cancel of an upload whose batches were never sent settles their '
        'stored requests as cancelled', () async {
      await h.manager.cancelRun(runId);
      await h.pump();

      for (final b in batchUuids) {
        expect(await recordOf(b), [('rejected', 'cancelled')]);
        expect(await batchStates(b), [
          ServerItemState.cancelled,
          ServerItemState.cancelled,
        ]);
      }
      expect(
        (await h.runs.forBinding(h.token)).single.state,
        UploadRunState.cancelled,
      );
      expect(h.api.calls.where((c) => c.startsWith('allocate')), isEmpty);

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
        now: () => DateTime.fromMillisecondsSinceEpoch(
          h.clock.nowUtcMs() + 31 * 86400000,
          isUtc: true,
        ),
      ).runOnce(h.token);

      for (final b in batchUuids) {
        expect(await recordOf(b), isEmpty);
      }
      expect(await h.intents(), isEmpty);
    });

    test('a Cancel keeps the stored request of a batch that may have been '
        'sent, and its files are cancelled on the server', () async {
      await h.db.customStatement(
        "UPDATE durable_submissions SET state = 'sent' "
        'WHERE operation_uuid = ?',
        [batchUuids.first],
      );

      await h.manager.cancelRun(runId);
      await h.pump();

      expect(await recordOf(batchUuids.first), [('sent', null)]);
      expect(await batchStates(batchUuids.first), [
        UploadIntentState.cancelling,
        UploadIntentState.cancelling,
      ]);
      expect(await recordOf(batchUuids.last), [('rejected', 'cancelled')]);

      final first = [
        for (final r in await h.intents())
          if (r['batch_uuid'] == batchUuids.first) r['item_uuid']! as String,
      ];
      h.api.onGetBatch = (b) async => b == batchUuids.first
          ? UploadBatch.fromJson(batchJson(b, itemCount: 2))
          : throw apiError(404, 'upload_batch_not_found', retryable: false);
      h.offline = false;
      h.manager.request('online', bypassBackoff: true);
      await h.manager.idle(waitForPass: true);
      await h.pump();

      for (final item in first) {
        expect(h.api.calls, contains('cancelItem $item'));
      }
      expect(await batchStates(batchUuids.first), [
        ServerItemState.cancelled,
        ServerItemState.cancelled,
      ]);
    });
  });

  group('a file a Cancel did not end', () {
    /// The server has lost the file's source: a Retry returns it to
    /// `allocated`, waiting for its bytes again.
    void retryNeedsBytes(UploadHarness k) {
      k.api.onGetItem = (item) async => UploadItem.fromJson(
        itemJson(
          item,
          batchUuid: 'u-1',
          state: 'failed',
          reviewVersion: 3,
          error: {'code': 'upload_source_missing', 'retryable': true},
        ),
      );
      k.api.onRetry = (item, version) async {
        k.api.onGetItem = (item) async => UploadItem.fromJson(
          itemJson(
            item,
            batchUuid: 'u-1',
            state: 'allocated',
            reviewVersion: version + 1,
          ),
        );
        return UploadItem.fromJson(
          itemJson(
            item,
            batchUuid: 'u-1',
            state: 'allocated',
            reviewVersion: version + 1,
          ),
        );
      };
    }

    int putsOf(UploadHarness k, String item) =>
        k.api.puts.where((p) => p.itemUuid == item).length;

    Future<void> failOnServer(UploadHarness k, String item) => k.store.update(
      k.token,
      [item],
      lastState: const Value('failed'),
      lastErrorCode: const Value('upload_source_missing'),
    );

    Future<void> oneFileChecked(UploadHarness k) async {
      await k.verify();
      await k.manager.addFiles([await k.file('a.flac', 'abc')]);
      await k.pump();
      k.api.openPuts.single.complete(state: 'validating', batchUuid: 'u-1');
      await k.pump();
      expect((await k.states())['u-2'], 'validating');
    }

    test("a file a run's Cancel kept is sent again after a Retry that needs "
        'its bytes', () async {
      await h.verify();
      await h.manager.addFiles([await h.file('a.flac', 'abc')]);
      await h.pump();
      final put = h.api.openPuts.single;
      expect(put.itemUuid, 'u-2');
      h.api.onGetItem = (item) async =>
          UploadItem.fromJson(itemJson(item, state: 'validating'));

      await h.manager.cancelRun(
        (await h.runs.forBinding(h.token)).single.runId,
      );
      await h.pump();

      expect(put.aborted, isTrue);
      expect(h.api.calls, isNot(contains('cancelItem u-2')));
      expect(await state('u-2'), 'validating');

      await failOnServer(h, 'u-2');
      retryNeedsBytes(h);
      final before = putsOf(h, 'u-2');
      expect(await h.manager.retry('u-2'), RetryOutcome.accepted);
      await h.pump();

      expect(putsOf(h, 'u-2'), before + 1);
    });

    test('a file whose own Cancel the server refused is sent again after a '
        'Retry that needs its bytes', () async {
      await addTwoVerified();
      h.api.openPuts.single.complete(state: 'validating');
      await h.pump();
      h.api.onCancel = (item) async =>
          throw apiError(409, 'upload_item_not_cancellable', retryable: false);
      h.api.onGetItem = (item) async =>
          UploadItem.fromJson(itemJson(item, state: 'validating'));
      await h.manager.cancel('u-2');
      await h.pump();
      expect(await state('u-2'), 'validating');
      for (final p in h.api.openPuts) {
        p.complete();
      }
      await h.pump();

      await failOnServer(h, 'u-2');
      retryNeedsBytes(h);
      final before = putsOf(h, 'u-2');
      await h.manager.retry('u-2');
      await h.pump();

      expect(putsOf(h, 'u-2'), before + 1);
    });

    // A path test, not a pin of cancel's read-back: the Retry below removes
    // the entry by itself.
    test(
      'a Cancel whose write did not land leaves the file sendable',
      () async {
        await oneFileChecked(h);
        await h.store.update(h.token, [
          'u-2',
        ], lastState: const Value('committing'));

        await h.manager.cancel('u-2');
        await h.pump();

        expect(await state('u-2'), 'committing');
        expect(h.api.calls, isNot(contains('cancelItem u-2')));

        await failOnServer(h, 'u-2');
        retryNeedsBytes(h);
        final before = putsOf(h, 'u-2');
        await h.manager.retry('u-2');
        await h.pump();

        expect(putsOf(h, 'u-2'), before + 1);
      },
    );

    test('a queued file whose Cancel could not be written is still sent, '
        'with no Retry', () async {
      final failing = _FailingWrite();
      final k = await UploadHarness.create(interceptor: failing);
      addTearDown(k.dispose);
      k.feature = h.feature;
      await k.verify();
      await k.manager.addFiles([
        await k.file('a.flac', 'abc'),
        await k.file('b.flac', 'abcd'),
      ]);
      await k.pump();
      final first = k.api.openPuts.single;
      expect(first.itemUuid, 'u-2');
      expect((await k.states())['u-3'], 'allocated');

      failing.failAt = 1;
      await expectLater(k.manager.cancel('u-3'), throwsA(isA<StateError>()));
      failing.failAt = null;
      expect((await k.states())['u-3'], 'allocated');

      first.complete();
      await k.pump();

      expect(putsOf(k, 'u-3'), 1);
      k.api.openPuts.single.complete();
      await k.pump();
      expect((await k.states())['u-3'], 'validating');
      expect(k.api.calls, isNot(contains('cancelItem u-3')));
    });
  });

  test('a cancel that reads its file just before a run cancel ended it '
      'leaves it cancelled', () async {
    final race = _EndedAfterRead();
    final k = await UploadHarness.create(interceptor: race);
    addTearDown(k.dispose);
    k.feature = h.feature;
    await k.verify();
    await k.manager.addFiles([
      await k.file('a.flac', 'abc'),
      await k.file('b.flac', 'abcd'),
    ]);
    await k.pump();
    expect((await k.states())['u-3'], 'allocated');

    race.item = 'u-3';
    await k.manager.cancel('u-3');
    expect((await k.states())['u-3'], 'cancelled');
    await k.pump();

    expect(race.item, isNull, reason: 'the cancel read its file');
    expect((await k.states())['u-3'], 'cancelled');
    expect(k.api.calls, isNot(contains('cancelItem u-3')));
  });

  group('a folder upload resumed after a restart, cancelled while it is '
      'prepared', () {
    /// A new manager (on Linux, the harness's device) finds a two-file folder
    /// upload left `preparing` and resumes it; the first file is stored, the
    /// second one's lookup is held. With [failCancel] the write that sets the
    /// upload `cancelled` fails once.
    Future<({UploadHarness k, String runId, _HoldAt held})> resumed({
      required bool failCancel,
    }) async {
      final k = await UploadHarness.create(
        interceptor: failCancel ? _FailingRunCancel() : null,
      );
      addTearDown(k.dispose);
      k.offline = true; // no pass writes while Cancel is written
      k.feature = const AdvertisedFeature(
        UploadsFeature(version: 1, limits: UploadLimits(maxFilesPerBatch: 1)),
        fromCache: false,
      );
      final root = Directory('${k.dir.path}/Music')..createSync();
      File('${root.path}/a.flac').writeAsStringSync('abc');
      final b = File('${root.path}/b.flac')..writeAsStringSync('abcd');
      final run = await k.runs.create(
        k.token,
        kind: UploadRunKind.folder,
        label: 'Music',
        rootPath: root.path,
        autoImport: false,
        filesFound: 2,
        bytesFound: 7,
      );
      final held = _HoldAt(b.path);
      k.shortcut = held;
      await k.manager.quiesce();
      k.manager = k.build();
      k.manager.start();
      await withinTime(
        held.whenReached,
        reason: 'the resumed upload to reach its second file',
      );
      return (k: k, runId: run.runId, held: held);
    }

    test(
      'whose Cancel could not be written prepares the rest of its files',
      () async {
        final (:k, :runId, :held) = await resumed(failCancel: true);

        final cancelling = k.manager.cancelRun(runId);
        held.release();
        await expectLater(cancelling, throwsA(anything));
        final run = await withinTime(
          waitForEmission<UploadRun>(
            subscribe: (onValue) {
              final sub = k.runs
                  .watchForBinding(k.token)
                  .map((runs) => runs.singleWhere((r) => r.runId == runId))
                  .listen(onValue);
              return sub.cancel;
            },
            matches: (r) => r.state != UploadRunState.preparing,
          ),
          reason: 'the resumed upload to end its preparation',
        );

        final intents = await k.store.forBinding(k.token);
        expect([for (final i in intents) i.displayName]..sort(), [
          'a.flac',
          'b.flac',
        ]);
        expect(run.filesPrepared, 2);
        expect(run.state, UploadRunState.sending);
      },
    );

    test(
      'whose Cancel was written ends cancelled and prepares nothing more',
      () async {
        final (:k, :runId, :held) = await resumed(failCancel: false);

        final cancelling = k.manager.cancelRun(runId);
        held.release();
        await cancelling;
        await k.pump();

        final run = (await k.runs.find(k.token, runId))!;
        expect(run.state, UploadRunState.cancelled);
        expect(run.filesPrepared, 1);
        final intents = await k.store.forBinding(k.token);
        expect([for (final i in intents) i.displayName], ['a.flac']);
      },
    );
  });
}

/// A preparation shortcut that holds the lookup of [path] until [release],
/// as a slow local step would; every file is then hashed.
class _HoldAt implements PreparationShortcut {
  _HoldAt(this.path);
  final String path;
  final _released = Completer<void>();
  final _reached = Completer<void>();

  /// Completes once the lookup of [path] has begun.
  Future<void> get whenReached => _reached.future;

  void release() => _released.complete();

  @override
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  ) async {
    if (path == this.path) {
      if (!_reached.isCompleted) _reached.complete();
      await _released.future;
    }
    return null;
  }
}

/// Throws once, at the write that sets a run `cancelled`, as a database
/// that fails there would.
class _FailingRunCancel extends QueryInterceptor {
  bool _armed = true;

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (_armed &&
        statement.contains('upload_runs') &&
        args.contains(UploadRunState.cancelled)) {
      _armed = false;
      throw StateError('write failed');
    }
    return super.runUpdate(executor, statement, args);
  }
}

/// Ends [item] (`cancelled`, as a run's cancel writes it) right after the
/// first read of its row, so the reader holds the state it had before.
class _EndedAfterRead extends QueryInterceptor {
  String? item;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final result = await super.runSelect(executor, statement, args);
    final target = item;
    if (target != null &&
        statement.contains('upload_intents') &&
        args.contains(target)) {
      item = null;
      await executor.runUpdate(
        "UPDATE upload_intents SET last_state = 'cancelled' "
        'WHERE item_uuid = ?',
        [target],
      );
    }
    return result;
  }
}

/// Throws at the [failAt]th write (counted from when it is set) that reaches
/// SQLite, as a kill there would leave the database.
class _FailingWrite extends QueryInterceptor {
  int? _failAt;
  int _seen = 0;

  set failAt(int? n) {
    _failAt = n;
    _seen = 0;
  }

  void _count() {
    if (_failAt == null) return;
    if (++_seen == _failAt) throw StateError('killed');
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    _count();
    return super.runUpdate(executor, statement, args);
  }
}
