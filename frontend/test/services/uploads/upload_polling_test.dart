// The batch list poll: while a run is active the app reads the batch list, 100
// summaries a page, every 5 s with Uploads open and every 15 s otherwise, and
// reads item pages only for the batches whose counts changed. A batch that
// holds only items waiting for review costs no item page. Nothing is polled
// offline, with a 401 parked or after another server answered.
import 'dart:async';

import 'package:drift/drift.dart' show Variable;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_polling.dart';
import 'package:frontend/services/uploads/upload_review_transport.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';

/// A batch list answer: [uuid] with the given non-zero state counts.
Map<String, dynamic> summary(String uuid, Map<String, int> counts) => {
  ...batchJson(uuid, itemCount: counts.values.fold(0, (a, b) => a + b)),
  'state_counts': counts,
};

/// Serves [all] a page at a time as the server does: the cursor is the
/// index of the next summary.
Future<UploadBatchPage> Function(String?) pagesOf(
  List<Map<String, dynamic>> Function() all, {
  int pageSize = 100,
}) => (after) async {
  final list = all();
  final from = after == null ? 0 : int.parse(after);
  final to = (from + pageSize).clamp(0, list.length);
  return UploadBatchPage.fromJson({
    'batches': list.sublist(from, to),
    'next_after': to < list.length ? '$to' : null,
  });
};

void main() {
  _hiddenIntervalTests();
  group('the batch list and its changes', () {
    late FakeUploadsApi api;
    late UploadHarness h;
    late UploadPolling polling;

    setUp(() async {
      h = await UploadHarness.create();
      api = FakeUploadsApi();
      polling = UploadPolling(
        api: api,
        clock: h.clock,
        timer: h.timers.call,
        isClosed: () => false,
        isVisible: () => true,
        isOffline: () => false,
        onTick: () {},
        requestPass: () {},
        anyRunActive: () async => true,
      );
    });
    tearDown(() => h.dispose());

    List<Map<String, dynamic>> five00({Set<int> changed = const {}}) => [
      for (var i = 0; i < 500; i++)
        summary('b-$i', {changed.contains(i) ? 'imported' : 'validating': 1}),
    ];

    test('500 batches are read in 5 requests of limit 100', () async {
      api.onListBatches = pagesOf(five00);
      await polling.refreshBatches();

      expect(api.calls.where((c) => c == 'listBatches').length, 5);
      expect(api.listBatchesLimits, everyElement(UploadPolling.batchPageSize));
      expect(UploadPolling.batchPageSize, 100);
      expect(polling.batches.value.length, 500);
    });

    test('the hidden list is due again after the clock steps back', () async {
      api.onListBatches = pagesOf(five00);
      await polling.refreshBatches();
      expect(polling.hiddenListDue, isFalse);

      h.clock.jumpWallClock(const Duration(hours: -1));

      expect(polling.hiddenListDue, isTrue);
    });

    test(
      'item pages are due only for the batches whose counts changed',
      () async {
        var changed = <int>{};
        api.onListBatches = pagesOf(() => five00(changed: changed));
        await polling.refreshBatches();
        final due = [
          for (var i = 0; i < 500; i++)
            if (polling.needsItems('b-$i', readUnlisted: false)) 'b-$i',
        ];
        expect(due.length, 500, reason: 'never read: all are due');
        due.forEach(polling.itemsRead);

        changed = {3, 250};
        await polling.refreshBatches();
        expect(
          [
            for (var i = 0; i < 500; i++)
              if (polling.needsItems('b-$i', readUnlisted: false)) 'b-$i',
          ],
          ['b-3', 'b-250'],
        );
      },
    );

    test(
      'a batch whose item pages were not read to the end stays due',
      () async {
        api.onListBatches = pagesOf(
          () => [
            summary('b-0', {'validating': 1}),
          ],
        );
        await polling.refreshBatches();
        await polling.refreshBatches();
        expect(polling.needsItems('b-0', readUnlisted: false), isTrue);
      },
    );

    test('a batch the list does not name is due only when asked for', () async {
      api.onListBatches = pagesOf(() => const []);
      await polling.refreshBatches();
      expect(polling.needsItems('gone', readUnlisted: true), isTrue);
      expect(polling.needsItems('gone', readUnlisted: false), isFalse);
    });

    test('batches holds the latest summary per batch and notifies on a '
        'change only', () async {
      var counts = {'validating': 1};
      api.onListBatches = pagesOf(() => [summary('b-0', counts)]);
      var notified = 0;
      polling.batches.addListener(() => notified++);

      await polling.refreshBatches();
      expect(notified, 1);
      expect(polling.batches.value['b-0']!.stateCounts, {'validating': 1});

      await polling.refreshBatches();
      expect(notified, 1, reason: 'the same summaries: no notification');

      counts = {'review_ready': 1};
      await polling.refreshBatches();
      expect(notified, 2);
      expect(polling.batches.value['b-0']!.stateCounts, {'review_ready': 1});
    });

    test('a read that throws leaves the summaries as they were', () async {
      api.onListBatches = pagesOf(
        () => [
          summary('b-0', {'validating': 1}),
        ],
      );
      await polling.refreshBatches();
      api.onListBatches = (after) async =>
          throw apiError(503, 'unavailable', retryable: true);
      await expectLater(polling.refreshBatches(), throwsA(isA<ApiException>()));
      expect(polling.batches.value.keys, ['b-0']);
    });

    test('a list that repeats a cursor is a failed read and keeps the old '
        'summaries', () async {
      api.onListBatches = pagesOf(
        () => [
          summary('a', {'validating': 1}),
          summary('b', {'validating': 1}),
          summary('c', {'validating': 1}),
        ],
      );
      await polling.refreshBatches();
      expect(polling.batches.value.keys, ['a', 'b', 'c']);

      // The fake ends the echo after 10 calls so a missing guard fails on
      // the call count instead of hanging.
      final afters = <String?>[];
      api.onListBatches = (after) async {
        afters.add(after);
        return UploadBatchPage.fromJson({
          'batches': [
            summary(after == null ? 'a' : 'b', {'validating': 1}),
          ],
          'next_after': afters.length < 10 ? 'x' : null,
        });
      };
      await expectLater(polling.refreshBatches(), throwsA(isA<StateError>()));
      expect(polling.batches.value.keys, ['a', 'b', 'c']);
      expect(afters, [null, 'x']);

      afters.clear();
      await expectLater(
        polling.refreshBatches(),
        throwsA(isA<BatchListRepeatedCursor>()),
      );
    });
  });

  group('the timer', () {
    late UploadHarness h;
    late UploadPolling polling;
    var visible = true;
    var offline = false;
    var active = true;
    var passes = 0;

    setUp(() async {
      visible = true;
      offline = false;
      active = true;
      passes = 0;
      h = await UploadHarness.create();
      polling = UploadPolling(
        api: h.api,
        clock: h.clock,
        timer: h.timers.call,
        isClosed: () => false,
        isVisible: () => visible,
        isOffline: () => offline,
        onTick: () {},
        requestPass: () => passes++,
        anyRunActive: () async => active,
      );
    });
    tearDown(() => h.dispose());

    Future<void> tick() async {
      h.timers.fire();
      await h.pump();
    }

    List<Duration> armed() => [for (final t in h.timers.active) t.duration];

    test('Uploads open: a pass every 5 s', () async {
      polling.arm();
      expect(armed(), [UploadPolling.visibleInterval]);
      await tick();
      expect(passes, 1);
      expect(armed(), [UploadPolling.visibleInterval]);
    });

    test('Uploads hidden and a run active: a pass every 15 s', () async {
      visible = false;
      polling.arm(hiddenRun: true);
      expect(armed(), [UploadPolling.hiddenInterval]);
      expect(UploadPolling.hiddenInterval, const Duration(seconds: 15));
      await tick();
      expect(passes, 1);
      expect(armed(), [UploadPolling.hiddenInterval]);
    });

    test('Uploads hidden, the run ended meanwhile: the poll stops', () async {
      visible = false;
      polling.arm(hiddenRun: true);
      active = false;
      await tick();
      expect(passes, 0);
      expect(armed(), isEmpty);
    });

    test('Uploads hidden, no run active: nothing is polled beyond the '
        'follow window', () async {
      visible = false;
      active = false;
      polling.followFromNow();
      polling.arm();
      await tick();
      expect(passes, 1, reason: 'inside the follow window');

      h.clock.advance(UploadPolling.followLimit + const Duration(seconds: 1));
      await tick();
      expect(passes, 1);
      expect(armed(), isEmpty);
    });

    test('offline with a run active: the timer waits, no pass', () async {
      visible = false;
      offline = true;
      polling.arm(hiddenRun: true);
      await tick();
      expect(passes, 0);
    });

    test('a hidden tick still reading whether a run is active stays stopped '
        'when the poll is cancelled meanwhile', () async {
      visible = false;
      final read = Completer<bool>();
      final slowRead = UploadPolling(
        api: h.api,
        clock: h.clock,
        timer: h.timers.call,
        isClosed: () => false,
        isVisible: () => visible,
        isOffline: () => offline,
        onTick: () {},
        requestPass: () => passes++,
        anyRunActive: () => read.future,
      );
      slowRead.arm(hiddenRun: true);
      h.timers.fire();
      slowRead.cancel();
      read.complete(true);
      await h.pump();

      expect(slowRead.armed, isFalse);
      expect(passes, 0);
    });

    test('a hidden tick whose read of the active run fails tries again at '
        'the slow interval', () async {
      visible = false;
      final failingRead = UploadPolling(
        api: h.api,
        clock: h.clock,
        timer: h.timers.call,
        isClosed: () => false,
        isVisible: () => visible,
        isOffline: () => offline,
        onTick: () {},
        requestPass: () => passes++,
        anyRunActive: () async => throw StateError('the read failed'),
      );
      failingRead.arm(hiddenRun: true);
      await tick();

      expect(failingRead.armed, isTrue);
      expect(armed(), [UploadPolling.hiddenInterval]);
      expect(passes, 0);
    });
  });

  group('anyActive', () {
    late UploadHarness h;
    setUp(() async => h = await UploadHarness.create());
    tearDown(() => h.dispose());

    Future<String> run(String state, List<String> intentStates) async {
      final r = await h.runs.create(
        h.token,
        kind: UploadRunKind.files,
        label: 'two files',
        autoImport: false,
      );
      if (state != UploadRunState.preparing) {
        await h.runs.update(h.token, r.runId, state: state);
      }
      for (var i = 0; i < intentStates.length; i++) {
        await h.store.insertAll(h.token, [
          NewUploadIntent(
            itemUuid: '${r.runId}-$i',
            batchUuid: 'b-${r.runId}',
            selectionIndex: i,
            displayName: 'f$i.flac',
            runId: r.runId,
            descriptor: UploadSourceDescriptor(
              path: '/music/${r.runId}-$i.flac',
              length: 5,
              sha256: 'ab' * 32,
              mtimeMs: null,
            ),
          ),
        ], state: .of(intentStates[i]));
      }
      return r.runId;
    }

    test('a preparing run with no intent yet is active', () async {
      expect(await h.runs.anyActive(h.token), isFalse);
      await run(UploadRunState.preparing, const []);
      expect(await h.runs.anyActive(h.token), isTrue);
    });

    test('a cancelled or stopped_at_limit run with an allocated intent is '
        'active', () async {
      await run(UploadRunState.cancelled, ['allocated']);
      expect(await h.runs.anyActive(h.token), isTrue);

      final h2 = await UploadHarness.create();
      addTearDown(h2.dispose);
      final r = await h2.runs.create(
        h2.token,
        kind: UploadRunKind.files,
        label: 'x',
        autoImport: false,
      );
      await h2.runs.update(
        h2.token,
        r.runId,
        state: UploadRunState.stoppedAtLimit,
      );
      await h2.store.insertAll(h2.token, [
        NewUploadIntent(
          itemUuid: 'i-1',
          batchUuid: 'b-1',
          selectionIndex: 0,
          displayName: 'f.flac',
          runId: r.runId,
          descriptor: const UploadSourceDescriptor(
            path: '/music/f.flac',
            length: 5,
            sha256: 'ab',
            mtimeMs: null,
          ),
        ),
      ], state: .allocated);
      expect(await h2.runs.anyActive(h2.token), isTrue);
    });

    test('a run whose intents are all ended, failed or rejected is not '
        'active', () async {
      await run(UploadRunState.sending, [
        'imported',
        'failed',
        'rejected',
        'cancelled',
      ]);
      expect(await h.runs.anyActive(h.token), isFalse);
    });

    test('a file held for review keeps its run active', () async {
      await run(UploadRunState.sending, ['review_ready']);
      expect(await h.runs.anyActive(h.token), isTrue);
    });

    test('a run waiting for its folder is not active, even with an allocated '
        'intent', () async {
      await run(UploadRunState.needsFolder, ['allocated']);
      expect(await h.runs.anyActive(h.token), isFalse);
    });

    test('a done run is never active', () async {
      await run(UploadRunState.done, ['validating']);
      expect(await h.runs.anyActive(h.token), isFalse);
    });

    test('while hidden, a run whose files wait only for the person is not '
        'active', () async {
      await run(UploadRunState.sending, [
        'review_ready',
        'duplicate_conflict',
        'needs_reselect',
        'source_changed',
      ]);
      expect(await h.runs.anyActiveWhileHidden(h.token), isFalse);
      expect(await h.runs.anyActive(h.token), isTrue);
    });

    test(
      'while hidden, one file the server checks keeps the run active',
      () async {
        await run(UploadRunState.sending, [
          'review_ready',
          'duplicate_conflict',
          'needs_reselect',
          'source_changed',
          'validating',
        ]);
        expect(await h.runs.anyActiveWhileHidden(h.token), isTrue);
      },
    );

    test('while hidden, a preparing run with no intent is active and a run '
        'waiting for its folder is not', () async {
      await run(UploadRunState.preparing, const []);
      expect(await h.runs.anyActiveWhileHidden(h.token), isTrue);
      final h2 = await UploadHarness.create();
      addTearDown(h2.dispose);
      final r = await h2.runs.create(
        h2.token,
        kind: UploadRunKind.files,
        label: 'two files',
        autoImport: false,
      );
      await h2.runs.update(
        h2.token,
        r.runId,
        state: UploadRunState.needsFolder,
      );
      await h2.store.insertAll(h2.token, [
        NewUploadIntent(
          itemUuid: '${r.runId}-0',
          batchUuid: 'b-${r.runId}',
          selectionIndex: 0,
          displayName: 'f0.flac',
          runId: r.runId,
          descriptor: UploadSourceDescriptor(
            path: '/music/${r.runId}-0.flac',
            length: 5,
            sha256: 'ab' * 32,
            mtimeMs: null,
          ),
        ),
      ], state: .allocated);
      expect(await h2.runs.anyActiveWhileHidden(h2.token), isFalse);
    });

    test(
      'the hidden question is one statement read through the run index',
      () async {
        final plan = await h.db
            .customSelect(
              'EXPLAIN QUERY PLAN ${UploadRunStore.hiddenActiveSql}',
              variables: [Variable<String>(h.token)],
            )
            .get();
        final details = [for (final r in plan) r.read<String>('detail')];
        expect(
          details.any(
            (d) =>
                d.contains('upload_intents') &&
                d.contains('idx_upload_intents_run') &&
                d.contains('run_id=?'),
          ),
          isTrue,
          reason:
              'upload_intents is read through its run index '
              'by run id:\n$details',
        );
        expect(
          details.where((d) => d.startsWith('SCAN upload_intents')),
          isEmpty,
          reason: 'no scan of upload_intents without an index:\n$details',
        );
      },
    );

    test('the question is one statement read through the run index, with no '
        'scan of the intents', () async {
      final plan = await h.db
          .customSelect(
            'EXPLAIN QUERY PLAN ${UploadRunStore.activeSql}',
            variables: [Variable<String>(h.token)],
          )
          .get();
      final details = [for (final r in plan) r.read<String>('detail')];
      expect(
        details.any(
          (d) =>
              d.contains('upload_intents') &&
              d.contains('idx_upload_intents_run') &&
              d.contains('run_id=?'),
        ),
        isTrue,
        reason:
            'upload_intents is read through its run index by run id:\n$details',
      );
      expect(
        details.where((d) => d.startsWith('SCAN upload_intents')),
        isEmpty,
        reason: 'no scan of upload_intents without an index:\n$details',
      );
    });
  });

  group('the manager poll', () {
    late UploadHarness h;
    late ValueNotifier<bool> visible;
    var counts = <String, Map<String, int>>{};
    var batchUuids = <String>[];

    setUp(() async {
      visible = ValueNotifier(false);
      h = await UploadHarness.create(visible: visible);
      h.feature = const AdvertisedFeature(
        UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 2)),
        fromCache: false,
      );
      await h.verify();
      await h.manager.addFiles([await h.file('a.flac', 'abc')]);
      await h.pump();
      h.api.openPuts.single.complete(state: 'validating', batchUuid: 'u-1');
      await h.pump();
      h.clock.advance(const Duration(minutes: 1));
      await h.manager.addFiles([await h.file('b.flac', 'abcd')]);
      await h.pump();
      final newer = (await h.intents()).singleWhere(
        (r) => r['item_uuid'] != 'u-2',
      );
      h.api.openPuts.single.complete(
        state: 'validating',
        batchUuid: newer['batch_uuid']! as String,
      );
      await h.pump();
      batchUuids = [
        for (final r in await h.intents()) r['batch_uuid']! as String,
      ];
      expect(batchUuids.toSet().length, 2);
      // The 500 summaries the server lists, two of them this device's.
      counts = {
        for (var i = 0; i < 498; i++) 'other-$i': {'imported': 1},
        for (final b in batchUuids) b: {'validating': 1},
      };
      h.api.onListBatches = pagesOf(
        () => [for (final e in counts.entries) summary(e.key, e.value)],
      );
      h.api.onListItems = (batch, after) async => UploadItemPage.fromJson({
        'items': [
          for (final r in await h.intents())
            if (r['batch_uuid'] == batch)
              itemJson(
                r['item_uuid']! as String,
                batchUuid: batch,
                state: 'validating',
              ),
        ],
        'next_after': null,
      });
      h.api.calls.clear();
    });
    tearDown(() => h.dispose());

    int listBatches() => h.api.calls.where((c) => c == 'listBatches').length;
    List<String> itemReads() => [
      for (final c in h.api.calls)
        if (c.startsWith('listItems ')) c.substring('listItems '.length),
    ];

    Future<void> poll() async {
      h.timers.fire();
      await h.pump();
    }

    test('one poll reads 5 batch pages and the item pages of the batches '
        'that changed', () async {
      // Entering the page also adopts the server's work (its own reads).
      visible.value = true;
      await h.pump();

      h.api.calls.clear();
      await poll();
      expect(listBatches(), 5);
      expect(itemReads(), isEmpty, reason: 'no count changed');

      counts[batchUuids.first] = {'validating': 1, 'imported': 1};
      h.api.calls.clear();
      await poll();
      expect(itemReads(), [batchUuids.first]);
    });

    test('a batch that holds only items waiting for review costs no item '
        'page', () async {
      h.api.onListItems = (batch, after) async => UploadItemPage.fromJson({
        'items': [
          for (final r in await h.intents())
            if (r['batch_uuid'] == batch)
              itemJson(
                r['item_uuid']! as String,
                batchUuid: batch,
                state: 'review_ready',
              ),
        ],
        'next_after': null,
      });
      visible.value = true;
      await h.pump();
      await poll();
      expect((await h.states()).values.toSet(), {'review_ready'});

      for (final b in batchUuids) {
        counts[b] = {'review_ready': 1, 'imported': 1};
      }
      h.api.calls.clear();
      await poll();
      expect(listBatches(), 5);
      expect(itemReads(), isEmpty);
    });

    test('Uploads hidden, the follow window over, every file held for review: '
        'no 15 s poll', () async {
      h.api.onListItems = (batch, after) async => UploadItemPage.fromJson({
        'items': [
          for (final r in await h.intents())
            if (r['batch_uuid'] == batch)
              itemJson(
                r['item_uuid']! as String,
                batchUuid: batch,
                state: 'review_ready',
              ),
        ],
        'next_after': null,
      });
      visible.value = true;
      await h.pump();
      await poll();
      expect((await h.states()).values.toSet(), {'review_ready'});

      visible.value = false;
      await h.pump();
      h.clock.advance(UploadPolling.followLimit + const Duration(minutes: 1));
      h.timers.fire();
      await h.pump();
      expect([
        for (final t in h.timers.active) t.duration,
      ], isNot(contains(UploadPolling.hiddenInterval)));

      h.api.calls.clear();
      h.clock.advance(UploadPolling.hiddenInterval);
      h.timers.fire(UploadPolling.hiddenInterval);
      await h.pump();
      expect(listBatches(), 0);
    });

    test('Uploads hidden, a run active, the follow window over: the poll '
        'comes every 15 s and reads the changed batches', () async {
      h.clock.advance(UploadPolling.followLimit + const Duration(minutes: 1));
      h.timers.fire();
      await h.pump();
      expect(
        [for (final t in h.timers.active) t.duration],
        [UploadPolling.hiddenInterval],
      );
      for (final b in batchUuids) {
        counts[b] = {'validating': 1, 'imported': 1};
      }
      h.api.calls.clear();
      h.clock.advance(UploadPolling.hiddenInterval);
      h.timers.fire(UploadPolling.hiddenInterval);
      await h.pump();
      expect(listBatches(), 5);
      expect(itemReads().toSet(), batchUuids.toSet());
      expect(
        [for (final t in h.timers.active) t.duration],
        [UploadPolling.hiddenInterval],
      );
    });

    test('offline: no poll', () async {
      h.offline = true;
      visible.value = true;
      await h.pump();
      h.api.calls.clear();
      await poll();
      expect(listBatches(), 0);
      expect(itemReads(), isEmpty);
    });

    test('a 401 parks the poll until the bound server is back', () async {
      visible.value = true;
      await h.pump();
      h.api.onListBatches = (after) async =>
          throw apiError(401, 'unauthorized');
      h.api.calls.clear();
      await poll();
      expect(listBatches(), 1);
      await poll();
      await poll();
      expect(listBatches(), 1, reason: 'parked');

      h.api.onListBatches = pagesOf(
        () => [for (final e in counts.entries) summary(e.key, e.value)],
      );
      h.manager.resumeAfterBoundServerBack();
      h.manager.request('boundServerBack', bypassBackoff: true);
      await h.pump();
      await poll();
      expect(listBatches(), greaterThan(1));
    });

    test('another server answering ends the poll', () async {
      h.clock.advance(UploadPolling.followLimit + const Duration(minutes: 1));
      h.timers.fire();
      await h.pump();
      h.api.onListBatches = (after) async =>
          throw ServerInstanceChangedException(
            boundInstanceId: 'inst-1',
            servedBy: 'inst-2',
          );
      h.api.calls.clear();
      h.clock.advance(UploadPolling.hiddenInterval);
      h.timers.fire(UploadPolling.hiddenInterval);
      await h.pump();
      expect(listBatches(), 1);
      await poll();
      await poll();
      expect(listBatches(), 1);
      expect(itemReads(), isEmpty);
    });
  });

  group('the batch list with the follow window open', () {
    late UploadHarness h;
    late ValueNotifier<bool> visible;

    setUp(() async {
      visible = ValueNotifier(false);
      h = await UploadHarness.create(
        visible: visible,
        review: FakeReviewTransport(
          answer: (kind, item) async => itemJson(
            item,
            batchUuid: 'u-1',
            state: 'committing',
            reviewVersion: 1,
          ),
        ),
      );
      h.feature = const AdvertisedFeature(
        UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
        fromCache: false,
      );
      await h.verify();
      await h.manager.addFiles([await h.file('a.flac', 'abc')]);
      await h.pump();
      h.api.openPuts.single.complete(state: 'review_ready', batchUuid: 'u-1');
      await h.pump();
      expect((await h.states())['u-2'], 'review_ready');

      // The user commits on the open page; the server keeps it committing.
      visible.value = true;
      await h.pump();
      await h.manager.submitReviewAction(
        'u-2',
        ReviewActionKind.commit,
        reviewVersion: 1,
        body: const {
          'base_review_version': 1,
          'edits': <String, Object?>{},
          'write_tags': false,
          'acknowledged_duplicates': {
            'library_tracks': <dynamic>[],
            'staged_items': <dynamic>[],
          },
        },
      );
      await h.pump();
      expect((await h.states())['u-2'], 'committing');
      h.api.onListItems = (batch, after) async => UploadItemPage.fromJson({
        'items': [
          if (batch == 'u-1')
            itemJson('u-2', batchUuid: batch, state: 'committing'),
        ],
        'next_after': null,
      });
    });
    tearDown(() => h.dispose());

    int listBatches() => h.api.calls.where((c) => c == 'listBatches').length;
    int itemReads() => h.api.calls.where((c) => c == 'listItems u-1').length;

    /// Moves 60 s on in steps of 5 s, firing each timer when it is due.
    Future<void> sixtySeconds() async {
      for (var s = 5; s <= 60; s += 5) {
        h.clock.advance(UploadPolling.visibleInterval);
        h.timers.fire(UploadPolling.visibleInterval);
        if (s % 15 == 0) h.timers.fire(UploadPolling.hiddenInterval);
        await h.pump();
      }
    }

    test('hidden: the batch list is read every 15 s at most, the followed '
        'item every 5 s', () async {
      visible.value = false;
      await h.pump();
      h.api.calls.clear();

      await sixtySeconds();
      expect(listBatches(), lessThanOrEqualTo(60 ~/ 15 + 1));
      expect(itemReads(), greaterThanOrEqualTo(12));
      expect((await h.states())['u-2'], 'committing');
    });

    test('visible: the batch list is read every 5 s', () async {
      h.api.calls.clear();

      await sixtySeconds();
      expect(listBatches(), greaterThanOrEqualTo(12));
    });
  });

  group('a batch whose items changed while its counts stayed the same', () {
    late UploadHarness h;
    late ValueNotifier<bool> visible;
    // What the server answers: the batch's summary and each item's state.
    var counts = <String, int>{};
    var updatedAt = 1;
    var states = <String, String>{};
    var errors = <String, String>{};
    var items = <String>[];
    const batch = 'u-1';
    const refused = 'upload_library_changed';

    Future<void> start(List<String> names) async {
      visible = ValueNotifier(false);
      h = await UploadHarness.create(
        visible: visible,
        review: FakeReviewTransport(
          answer: (kind, item) async => itemJson(
            item,
            batchUuid: 'u-1',
            state: 'committing',
            reviewVersion: 1,
          ),
        ),
      );
      h.feature = AdvertisedFeature(
        UploadsFeature(
          version: 1,
          limits: UploadLimits(receivesPerDevice: names.length),
        ),
        fromCache: false,
      );
      await h.verify();
      await h.manager.addFiles([
        for (final n in names) await h.file(n, 'abc$n'),
      ]);
      await h.pump();
      for (final put in h.api.openPuts) {
        put.complete(state: 'validating', batchUuid: batch);
      }
      await h.pump();
      final rows = await h.intents();
      expect({for (final r in rows) r['batch_uuid']}, {batch});
      items = [for (final r in rows) r['item_uuid']! as String];
      states = {for (final i in items) i: 'validating'};
      errors = {};
      counts = {'validating': items.length};
      updatedAt = 1;
      h.api.onListBatches = pagesOf(
        () => [
          {...summary(batch, counts), 'updated_at': updatedAt},
        ],
      );
      h.api.onListItems = (b, after) async => UploadItemPage.fromJson({
        'items': [
          if (b == batch)
            for (final i in items)
              itemJson(
                i,
                batchUuid: b,
                state: states[i]!,
                error: errors[i] == null
                    ? null
                    : {'code': errors[i], 'retryable': false},
              ),
        ],
        'next_after': null,
      });
      // Entering Uploads reads the server's work once (its own reads).
      visible.value = true;
      await h.pump();
    }

    tearDown(() => h.dispose());

    int itemReads() => h.api.calls.where((c) => c == 'listItems $batch').length;

    Future<void> poll() async {
      h.api.calls.clear();
      h.timers.fire();
      await h.pump();
    }

    Future<void> commit(String item) async {
      await h.manager.submitReviewAction(
        item,
        ReviewActionKind.commit,
        reviewVersion: 1,
        body: const {
          'base_review_version': 1,
          'edits': <String, Object?>{},
          'write_tags': false,
          'acknowledged_duplicates': {
            'library_tracks': <dynamic>[],
            'staged_items': <dynamic>[],
          },
        },
      );
      await h.pump();
      expect((await h.states())[item], 'committing');
    }

    Future<Map<String, String?>> storedErrors() async => {
      for (final r in await h.intents())
        r['item_uuid']! as String: r['last_error_code'] as String?,
    };

    test(
      'the same counts with a later update time read the items again',
      () async {
        await start(['a.flac', 'b.flac']);
        final [x, y] = items;

        // The server puts both up for review.
        states = {x: 'review_ready', y: 'review_ready'};
        counts = {'review_ready': 2};
        updatedAt = 2;
        await poll();
        expect((await h.states()).values.toSet(), {'review_ready'});

        // This device imports x; the read that follows sees it importing.
        await commit(x);
        states = {x: 'committing', y: 'review_ready'};
        counts = {'review_ready': 1, 'committing': 1};
        updatedAt = 3;
        await poll();
        expect(itemReads(), 1);

        // The server could not import x and put it back for review, while
        // another device imported y: the counts are the same as at that read.
        states = {x: 'review_ready', y: 'committing'};
        errors = {x: refused};
        updatedAt = 4;
        await poll();

        expect(itemReads(), 1, reason: 'a later update time: read again');
        expect((await h.states())[x], 'review_ready');
        expect((await storedErrors())[x], refused);

        // Where the Uploads rows are worded: x can't be imported and keeps
        // its Cancel.
        final row = overviewOfIntents(
          intents: await h.store.forBinding(h.token),
          progress: const {},
          availability: UploadsAvailability.available,
        ).rows.singleWhere((r) => r.itemUuid == x);
        expect(row.statusText, "Can't be imported");
        expect(row.offersCancel, isTrue);
        expect(row.canCancel, isTrue);
      },
    );

    test('after a commit the server accepted, the next poll reads the items '
        'even when the summary is what it was', () async {
      await start(['a.flac']);
      final [x] = items;
      states = {x: 'review_ready'};
      counts = {'review_ready': 1};
      updatedAt = 2;
      await poll();
      expect(itemReads(), 1);
      expect((await h.states())[x], 'review_ready');

      await commit(x);
      // The summary is byte for byte the one of the last complete read.
      errors = {x: refused};
      await poll();

      expect(itemReads(), 1, reason: 'the app changed the item itself');
      expect((await h.states())[x], 'review_ready');
      expect((await storedErrors())[x], refused);
    });

    test(
      'nothing changed and nothing done here: no item page is read',
      () async {
        await start(['a.flac']);
        await poll();
        await poll();
        expect(itemReads(), 0);
      },
    );
  });

  group('the batch list once no run is active', () {
    late UploadHarness h;
    late ValueNotifier<bool> visible;
    // What the server lists: each batch's state counts.
    var listed = <String, Map<String, int>>{};
    // What the server answers for each item of a batch.
    var itemStates = <String, String>{};

    setUp(() async {
      visible = ValueNotifier(false);
      listed = {};
      itemStates = {};
      h = await UploadHarness.create(visible: visible);
      await h.verify();
      h.api.onListBatches = pagesOf(
        () => [for (final e in listed.entries) summary(e.key, e.value)],
      );
      h.api.onListItems = (batch, after) async => UploadItemPage.fromJson({
        'items': [
          for (final e in itemStates.entries)
            itemJson(e.key, batchUuid: batch, state: e.value),
        ],
        'next_after': null,
      });
    });
    tearDown(() => h.dispose());

    int listBatches() => h.api.calls.where((c) => c == 'listBatches').length;

    Future<void> poll() async {
      h.timers.fire();
      await h.pump();
    }

    Future<String> sendingRun() async {
      final run = await h.runs.create(
        h.token,
        kind: UploadRunKind.files,
        label: 'files',
        autoImport: false,
      );
      await h.runs.update(h.token, run.runId, state: UploadRunState.sending);
      return run.runId;
    }

    Future<void> insert(String itemUuid, String state, {String? runId}) =>
        h.store.insertAll(h.token, [
          NewUploadIntent(
            itemUuid: itemUuid,
            batchUuid: 'b-1',
            selectionIndex: 0,
            displayName: '$itemUuid.flac',
            runId: runId,
            descriptor: UploadSourceDescriptor(
              path: '/music/$itemUuid.flac',
              length: 5,
              sha256: 'ab' * 32,
              mtimeMs: null,
            ),
          ),
        ], state: .of(state));

    test("a ZIP's run is done at expanded and the list is still read while "
        'its files are checked', () async {
      final runId = await sendingRun();
      // The archive is unpacked; its files carry no run.
      await insert('zip', 'expanded', runId: runId);
      await insert('c-1', 'validating');
      await insert('c-2', 'validating');
      itemStates = {'c-1': 'validating', 'c-2': 'validating'};
      listed = {
        'b-1': {'expanded': 1, 'validating': 2},
      };
      visible.value = true;
      await h.pump();
      expect(await h.runs.anyActive(h.token), isFalse);
      expect(
        (await h.runs.forBinding(h.token)).single.state,
        UploadRunState.done,
      );

      for (final c in [
        {'expanded': 1, 'validating': 2},
        {'expanded': 1, 'validating': 1, 'imported': 1},
        {'expanded': 1, 'imported': 2},
      ]) {
        listed = {'b-1': c};
        final imported = c['imported'] ?? 0;
        itemStates = {
          'c-1': imported >= 1 ? 'imported' : 'validating',
          'c-2': imported >= 2 ? 'imported' : 'validating',
        };
        h.api.calls.clear();
        await poll();
        expect(listBatches(), 1, reason: 'the list is read in each poll');
        expect(h.manager.batches.value['b-1']?.stateCounts, c);
      }
    });

    test(
      "a cancel that ends a run's last file is followed by one list read",
      () async {
        final runId = await sendingRun();
        await insert('i-1', 'imported', runId: runId);
        await insert('i-2', 'review_ready', runId: runId);
        listed = {
          'b-1': {'imported': 1, 'review_ready': 1},
        };
        visible.value = true;
        await h.pump();
        expect(await h.runs.anyActive(h.token), isTrue);

        listed = {
          'b-1': {'imported': 1, 'cancelled': 1},
        };
        h.api.calls.clear();
        await h.manager.cancel('i-2');
        await h.pump();
        await poll();
        await poll();
        expect(await h.runs.anyActive(h.token), isFalse);
        expect(listBatches(), 1);
        expect(h.manager.batches.value['b-1']?.stateCounts, {
          'imported': 1,
          'cancelled': 1,
        });
      },
    );

    test('a poll whose item read ends a row owes one more list read', () async {
      // A ZIP's file: it carries no run.
      await insert('c-1', 'validating');
      listed = {
        'b-1': {'validating': 1},
      };
      itemStates = {'c-1': 'validating'};
      visible.value = true;
      await h.pump();

      // The list still says committing; the file ends before its item read.
      listed = {
        'b-1': {'committing': 1},
      };
      itemStates = {'c-1': 'imported'};
      await poll();
      expect((await h.intents()).single['last_state'], 'imported');

      listed = {
        'b-1': {'imported': 1},
      };
      h.api.calls.clear();
      await poll();
      expect(listBatches(), 1, reason: 'the ended row owes one list read');
      expect(h.manager.batches.value['b-1']?.stateCounts, {'imported': 1});
    });

    test('a batch on another device is read again only when its summary '
        'changed', () async {
      // Rows another device is still sending: they carry no run here.
      await insert('o-1', 'on_other_device');
      await insert('o-2', 'on_other_device');
      itemStates = {'o-1': 'allocated', 'o-2': 'allocated'};
      listed = {
        'b-1': {'allocated': 2},
      };
      visible.value = true;
      await h.pump();
      expect(await h.runs.anyActive(h.token), isFalse);

      int itemReads() => h.api.calls.where((c) => c == 'listItems b-1').length;
      final lists = <int>[];
      final reads = <int>[];
      for (var tick = 0; tick < 3; tick++) {
        h.api.calls.clear();
        await poll();
        lists.add(listBatches());
        reads.add(itemReads());
      }
      expect(lists, [1, 1, 1], reason: 'the list is read at each tick');
      expect(reads.skip(1), [
        0,
        0,
      ], reason: 'an unchanged summary reads no item page');

      // The other device sends one file: the counts change.
      listed = {
        'b-1': {'allocated': 1, 'receiving': 1},
      };
      itemStates = {'o-1': 'receiving', 'o-2': 'allocated'};
      h.api.calls.clear();
      await poll();
      expect(itemReads(), 1, reason: 'changed counts: read once');
      h.api.calls.clear();
      await poll();
      expect(itemReads(), 0);
      expect((await h.states()).values.toSet(), {'on_other_device'});
    });

    test('a file another device has been sending for minutes keeps the line '
        'up on the batch list alone, and the line lapses a minute after the '
        'count ends', () async {
      await insert('o-1', 'on_other_device');
      itemStates = {'o-1': 'receiving'};
      listed = {
        'b-1': {'receiving': 1},
      };
      visible.value = true;
      await h.pump();
      int itemReads() => h.api.calls.where((c) => c == 'listItems b-1').length;
      expect(itemReads(), greaterThan(0), reason: 'the first read sees it');
      expect(h.manager.otherDeviceSending.value, {'b-1'});
      h.api.calls.clear();

      // Five minutes of 5 s ticks with the same summary.
      for (var tick = 0; tick < 60; tick++) {
        h.clock.advance(const Duration(seconds: 5));
        await poll();
        expect(h.manager.otherDeviceSending.value, {
          'b-1',
        }, reason: 'tick $tick');
      }
      expect(itemReads(), 0, reason: 'an unchanged summary reads no item page');

      // The server stops counting a receiving file.
      listed = {
        'b-1': {'allocated': 1},
      };
      itemStates = {'o-1': 'allocated'};
      h.clock.advance(const Duration(seconds: 5));
      await poll();
      expect(h.manager.otherDeviceSending.value, {'b-1'});
      h.clock.advance(const Duration(seconds: 60));
      await poll();
      expect(h.manager.otherDeviceSending.value, isEmpty);
    });

    test('the first visible pass reads the list with no run active', () async {
      listed = {
        'other-device': {'imported': 3},
      };
      visible.value = true;
      await h.pump();
      expect(h.manager.batches.value['other-device']?.stateCounts, {
        'imported': 3,
      });
    });
  });

  test('a Retry in a finished upload is followed while Uploads is hidden, '
      'and the upload ends again after the import', () async {
    final h = await UploadHarness.create(visible: ValueNotifier(false));
    addTearDown(h.dispose);
    h.feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
      fromCache: false,
    );
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    h.api.openPuts.single.complete(state: 'failed', batchUuid: 'u-1');
    await h.pump();
    Future<String> runState() async =>
        (await h.runs.forBinding(h.token)).single.state;
    List<Duration> armed() => [for (final t in h.timers.active) t.duration];
    expect(await runState(), UploadRunState.done);

    h.clock.advance(UploadPolling.followLimit + const Duration(minutes: 1));
    h.timers.fire();
    await h.pump();
    expect(armed(), isNot(contains(UploadPolling.hiddenInterval)));

    h.api.onGetItem = (item) async => UploadItem.fromJson(
      itemJson(
        item,
        batchUuid: 'u-1',
        state: 'failed',
        reviewVersion: 3,
        error: {'code': 'probe_timeout', 'retryable': true},
      ),
    );
    h.api.onRetry = (item, version) async => UploadItem.fromJson(
      itemJson(
        item,
        batchUuid: 'u-1',
        state: 'validating',
        reviewVersion: version + 1,
      ),
    );
    await h.manager.retry('u-2');
    await h.pump();

    expect(await runState(), UploadRunState.sending);
    expect(await h.runs.anyActiveWhileHidden(h.token), isTrue);
    expect(armed(), contains(UploadPolling.hiddenInterval));

    h.api.onListBatches = pagesOf(
      () => [
        summary('u-1', {'imported': 1}),
      ],
    );
    h.api.onListItems = (batch, after) async => UploadItemPage.fromJson({
      'items': [itemJson('u-2', batchUuid: 'u-1', state: 'imported')],
      'next_after': null,
    });
    h.clock.advance(UploadPolling.hiddenInterval);
    h.timers.fire(UploadPolling.hiddenInterval);
    await h.pump();

    expect((await h.states())['u-2'], 'imported');
    expect(await runState(), UploadRunState.done);
  });
}

void _hiddenIntervalTests() {
  group('the hidden page\'s batch list', () {
    test('is read at every slow tick, although a read is made sooner after '
        'its tick than the one before', () async {
      final h = await UploadHarness.create();
      addTearDown(h.dispose);
      final api = FakeUploadsApi()..onListBatches = pagesOf(() => []);
      var untilRead = Duration.zero;
      late final UploadPolling polling;
      var read = Completer<void>();
      polling = UploadPolling(
        api: api,
        clock: h.clock,
        timer: h.timers.call,
        isClosed: () => false,
        isVisible: () => false,
        isOffline: () => false,
        onTick: () {},
        requestPass: () {
          h.clock.advance(untilRead);
          if (polling.hiddenListDue) {
            unawaited(polling.refreshBatches().then((_) => read.complete()));
          } else {
            read.complete();
          }
        },
        anyRunActive: () async => true,
      );
      polling.arm(hiddenRun: true);

      var sinceTick = Duration.zero;
      for (final delay in [20, 15, 10, 5]) {
        h.clock.advance(UploadPolling.hiddenInterval - sinceTick);
        untilRead = Duration(milliseconds: delay);
        read = Completer<void>();
        h.timers.fire(UploadPolling.hiddenInterval);
        await read.future;
        sinceTick = untilRead;
      }
      polling.cancel();

      expect(api.calls.where((c) => c == 'listBatches'), hasLength(4));
    });
  });
}
