// Server-status polling (requests go through the same runner, no bespoke loop).
// Polling runs only while the Uploads page says it is visible (a seam the page
// drives; default not visible), while online, and while an item is in a state
// the server changes on its own; it reads the batch's item pages and stores
// each item's new state.
import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_polling.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';

void main() {
  late UploadHarness h;
  late ValueNotifier<bool> visible;

  setUp(() async {
    visible = ValueNotifier(false);
    h = await UploadHarness.create(visible: visible);
    h.feature = const AdvertisedFeature(
      UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 1)),
      fromCache: false,
    );
    await h.verify();
    await h.manager.addFiles([await h.file('a.flac', 'abc')]);
    await h.pump();
    h.api.openPuts.single.complete(state: 'validating', batchUuid: 'u-1');
    await h.pump();
  });
  tearDown(() => h.dispose());

  int lists() => h.api.calls.where((c) => c.startsWith('listItems')).length;

  void poll() => h.timers.fire(UploadPolling.visibleInterval);

  void serverSays(String state, {String? nextAfter}) {
    h.api.onListItems = (batch, after) async => UploadItemPage.fromJson({
      'items': [itemJson('u-2', batchUuid: batch, state: state)],
      'next_after': nextAfter,
    });
  }

  test('not visible: no poll', () async {
    serverSays('review_ready');
    poll();
    h.timers.fire();
    await h.pump();
    expect(lists(), 0);
    expect((await h.states())['u-2'], 'validating');
  });

  test('visible: the poll reads the batch and stores the new state; '
      'hidden again, it stops', () async {
    serverSays('validating');
    visible.value = true;
    await h.pump();
    poll();
    await h.pump();
    expect(lists(), greaterThanOrEqualTo(1));

    serverSays('review_ready');
    poll();
    await h.pump();
    expect((await h.states())['u-2'], 'review_ready');

    visible.value = false;
    await h.pump();
    final before = lists();
    poll();
    await h.pump();
    expect(lists(), before);
    expect([
      for (final t in h.timers.active)
        if (t.duration == UploadPolling.visibleInterval) t,
    ], isEmpty);
  });

  test('visible but offline: no poll', () async {
    h.offline = true;
    visible.value = true;
    await h.pump();
    poll();
    await h.pump();
    expect(lists(), 0);
  });

  test('nothing the server changes on its own: no poll', () async {
    serverSays('review_ready');
    visible.value = true;
    await h.pump();
    poll();
    await h.pump();
    expect((await h.states())['u-2'], 'review_ready');
    final before = lists();

    poll();
    await h.pump();
    expect(lists(), before);
  });

  // An unpacked archive (`expanded`) is ended; the server never changes it on
  // its own, so its batch is not polled again. Polling it for ever stalled
  // every newer batch once the server pruned the old one (30-day retention
  // answers 404).
  test('U31-A-08 an unpacked archive is not polled again', () async {
    serverSays('expanded');
    visible.value = true;
    await h.pump();
    poll();
    await h.pump();
    expect((await h.states())['u-2'], 'expanded');
    final before = lists();

    poll();
    await h.pump();
    expect(lists(), before);
  });

  test('TR-UPLOAD-05 a pruned batch with an unpacked archive does not stop '
      'the poll of a newer batch', () async {
    serverSays('expanded');
    visible.value = true;
    await h.pump();
    poll();
    await h.pump();
    expect((await h.states())['u-2'], 'expanded');

    h.clock.advance(const Duration(minutes: 1));
    await h.manager.addFiles([await h.file('b.flac', 'abcd')]);
    await h.pump();
    final newer = (await h.intents()).singleWhere(
      (r) => r['item_uuid'] != 'u-2',
    );
    final item = newer['item_uuid']! as String;
    final batch = newer['batch_uuid']! as String;
    expect(batch, isNot('u-1'));
    h.api.openPuts.single.complete(state: 'validating', batchUuid: batch);
    await h.pump();
    expect((await h.states())[item], 'validating');

    h.api.onListItems = (b, after) async {
      if (b == 'u-1') {
        throw apiError(404, 'upload_batch_not_found', retryable: false);
      }
      return UploadItemPage.fromJson({
        'items': [itemJson(item, batchUuid: b, state: 'review_ready')],
        'next_after': null,
      });
    };
    poll();
    await h.pump();
    expect((await h.states())[item], 'review_ready');
  });

  // Each batch's status read is caught on its own. The server prunes a batch 30
  // days after its items ended; its listing then answers 404
  // `upload_batch_not_found`. For this binding's own row that means "ended and
  // forgotten": the row ends as `expired` (it is not polled again) and newer
  // batches keep being read.
  group('TR-UPLOAD-05 r4 one batch\'s failed read', () {
    /// A newer batch with one `validating` row; returns its item and batch.
    Future<(String, String)> newerBatch() async {
      h.clock.advance(const Duration(minutes: 1));
      await h.manager.addFiles([await h.file('b.flac', 'abcd')]);
      await h.pump();
      final newer = (await h.intents()).singleWhere(
        (r) => r['item_uuid'] != 'u-2',
      );
      final item = newer['item_uuid']! as String;
      final batch = newer['batch_uuid']! as String;
      h.api.openPuts.single.complete(state: 'validating', batchUuid: batch);
      await h.pump();
      expect((await h.states())[item], 'validating');
      return (item, batch);
    }

    Future<String?> errorOf(String item) async =>
        (await h.intents()).singleWhere(
              (r) => r['item_uuid'] == item,
            )['last_error_code']
            as String?;

    int listsOf(String batch) =>
        h.api.calls.where((c) => c == 'listItems $batch').length;

    UploadItemPage readyPage(String item, String batch) =>
        UploadItemPage.fromJson({
          'items': [itemJson(item, batchUuid: batch, state: 'review_ready')],
          'next_after': null,
        });

    test('a stale committing row in a pruned batch ends as expired, and the '
        'newer batch is still polled', () async {
      // Left committing when the page closed mid-commit, long ago.
      await h.store.update(h.token, [
        'u-2',
      ], lastState: const Value('committing'));
      final (item, _) = await newerBatch();
      h.api.onListItems = (b, after) async {
        if (b == 'u-1') {
          throw apiError(404, 'upload_batch_not_found', retryable: false);
        }
        return readyPage(item, b);
      };
      visible.value = true;
      await h.pump();
      poll();
      await h.pump();

      expect((await h.states())[item], 'review_ready');
      expect((await h.states())['u-2'], 'expired');
      expect(await errorOf('u-2'), 'upload_batch_not_found');

      // Ended: the pruned batch is not read again.
      final before = listsOf('u-1');
      poll();
      await h.pump();
      expect(listsOf('u-1'), before);
    });

    test('another 404 (no upload_batch_not_found) is no proof the batch '
        'ended: the row stays, the newer batch is still polled', () async {
      final (item, _) = await newerBatch();
      h.api.onListItems = (b, after) async {
        if (b == 'u-1') throw ApiException(404, 'Not Found');
        return readyPage(item, b);
      };
      visible.value = true;
      await h.pump();
      poll();
      await h.pump();

      expect((await h.states())[item], 'review_ready');
      expect((await h.states())['u-2'], 'validating');
      expect(await errorOf('u-2'), isNull);
    });

    test('a transient failure of one batch: the row stays, the newer batch '
        'is still polled', () async {
      final (item, _) = await newerBatch();
      h.api.onListItems = (b, after) async {
        if (b == 'u-1') throw apiError(503, 'unavailable', retryable: true);
        return readyPage(item, b);
      };
      visible.value = true;
      await h.pump();
      poll();
      await h.pump();

      expect((await h.states())[item], 'review_ready');
      expect((await h.states())['u-2'], 'validating');
    });

    test('another server answering: nothing is written and no other batch '
        'is read in that pass', () async {
      final (item, batch) = await newerBatch();
      h.api.onListItems = (b, after) async {
        if (b == 'u-1') {
          throw ServerInstanceChangedException(
            boundInstanceId: 'inst-1',
            servedBy: 'inst-2',
          );
        }
        return readyPage(item, b);
      };
      visible.value = true;
      await h.pump();
      poll();
      await h.pump();

      expect((await h.states())['u-2'], 'validating');
      expect((await h.states())[item], 'validating');
      expect(listsOf(batch), 0);
    });
  });

  test(
    'TR-UPLOAD-03 the poll keeps the failed item\'s retryable flag',
    () async {
      h.api.onListItems = (batch, after) async => UploadItemPage.fromJson({
        'items': [
          {
            ...itemJson('u-2', batchUuid: batch, state: 'failed'),
            'error': {'code': 'insufficient_storage', 'retryable': true},
          },
        ],
        'next_after': null,
      });
      visible.value = true;
      await h.pump();
      poll();
      await h.pump();
      expect((await h.states())['u-2'], 'failed');
      final stored = await h.db
          .customSelect(
            "SELECT last_error_retryable AS f FROM upload_intents "
            "WHERE item_uuid = 'u-2'",
          )
          .getSingle();
      expect(stored.data['f'], 1);
    },
  );

  test('every page of the batch is read', () async {
    final afters = <String?>[];
    h.api.onListItems = (batch, after) async {
      afters.add(after);
      return UploadItemPage.fromJson({
        'items': [itemJson('u-2', batchUuid: batch, state: 'validating')],
        'next_after': after == null ? 'cursor-2' : null,
      });
    };
    visible.value = true;
    await h.pump();
    poll();
    await h.pump();
    expect(afters.take(2), [null, 'cursor-2']);
  });

  test('the poll reads item pages 100 at a time', () async {
    // 250 items in pages of 100 by cursor; the local row u-2 is the last.
    h.api.onListItems = (batch, after) async {
      final start = after == null ? 0 : int.parse(after);
      final end = start + 100 > 250 ? 250 : start + 100;
      return UploadItemPage.fromJson({
        'items': [
          for (var i = start; i < end; i++)
            itemJson(
              i == 249 ? 'u-2' : 'x-$i',
              batchUuid: batch,
              state: i == 249 ? 'review_ready' : 'validating',
            ),
        ],
        'next_after': end < 250 ? '$end' : null,
      });
    };
    visible.value = true;
    await h.pump();
    // Entering the page polls once.
    expect(h.api.listItemsLimits, [100, 100, 100]);
    expect((await h.states())['u-2'], 'review_ready');
  });

  group('a send slot the server keeps busy', () {
    /// A second file whose transfer is open; returns its item.
    Future<String> sending() async {
      await h.manager.addFiles([await h.file('b.flac', 'abcd')]);
      await h.pump();
      return h.api.openPuts.single.itemUuid;
    }

    void refuse(int retryAfterS) {
      h.api.openPuts.single.fail(
        apiError(
          503,
          'upload_slots_busy',
          retryable: true,
          retryAfterS: retryAfterS,
        ),
      );
    }

    test('passes that end while the slot waits do not lengthen the wait: '
        'the file is sent again at the slot\'s time', () async {
      final item = await sending();
      int puts() => h.api.calls.where((c) => c == 'putContent $item').length;
      refuse(1);
      await h.pump();
      // Other work asks for passes while the slot still waits.
      for (var i = 0; i < 4; i++) {
        h.clock.advance(const Duration(milliseconds: 100));
        h.manager.request('other', bypassBackoff: true);
        await h.pump();
      }
      expect(puts(), 1);

      h.clock.advance(const Duration(milliseconds: 600));
      for (final t in h.timers.active) {
        if (t.duration <= const Duration(milliseconds: 600)) t.fire();
      }
      await h.pump();
      expect(puts(), 2);
    });

    test('the poll goes on while the slot waits', () async {
      serverSays('validating');
      visible.value = true;
      await h.pump();
      await sending();
      refuse(30);
      await h.pump();

      serverSays('review_ready');
      poll();
      await h.pump();
      expect((await h.states())['u-2'], 'review_ready');
    });
  });

  test('a cursor the server already gave ends the read of the batch', () async {
    final afters = <String?>[];
    h.api.onListItems = (batch, after) async {
      afters.add(after);
      // Without the guard the read would never end; fail instead.
      if (afters.length > 20) throw StateError('the same page for ever');
      return UploadItemPage.fromJson({
        'items': [itemJson('u-2', batchUuid: batch, state: 'review_ready')],
        'next_after': 'x',
      });
    };
    // Entering the page polls once.
    visible.value = true;
    await h.pump();
    expect(afters, [null, 'x']);
    expect((await h.states())['u-2'], 'review_ready');
  });

  group('the Cancel box asks for one pass at once', () {
    int batchLists() => h.api.calls.where((c) => c == 'listBatches').length;

    test(
      'visible: one more batch-list request, the timer not advanced',
      () async {
        serverSays('validating');
        visible.value = true;
        await h.pump();
        final before = batchLists();
        h.manager.pollNow();
        await h.pump();
        expect(batchLists(), before + 1);
      },
    );

    test('offline: no request', () async {
      visible.value = true;
      await h.pump();
      h.offline = true;
      final before = batchLists();
      h.manager.pollNow();
      await h.pump();
      expect(batchLists(), before);
    });

    test('page hidden: no request', () async {
      final before = batchLists();
      h.manager.pollNow();
      await h.pump();
      expect(batchLists(), before);
    });
  });
}
