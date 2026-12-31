// Every file ends in the state the server has it in, also after an answer that
// was lost or a change made elsewhere.
import 'dart:async';

import 'package:drift/drift.dart' show QueryExecutor, QueryInterceptor;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_polling.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_types.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/upload_manager_harness.dart';

Future<UploadHarness> _harness({
  ValueListenable<bool>? visible,
  int slots = 2,
  QueryInterceptor? interceptor,
}) async {
  final h = await UploadHarness.create(
    visible: visible,
    interceptor: interceptor,
  );
  addTearDown(h.dispose);
  h.feature = AdvertisedFeature(
    UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: slots)),
    fromCache: false,
  );
  return h;
}

/// Adds a file for each of [contents]; they are the items u-2, u-3 and so on
/// of the batch u-1.
Future<List<FileUploadSource>> _add(
  UploadHarness h,
  List<String> contents,
) async {
  final files = [
    for (final (i, content) in contents.indexed)
      await h.file('file-$i.flac', content),
  ];
  await h.manager.addFiles(files);
  return files;
}

UploadItem _item(
  String itemUuid,
  String state, {
  int version = 0,
  String? code,
  bool retryable = true,
}) => UploadItem.fromJson(
  itemJson(
    itemUuid,
    batchUuid: 'u-1',
    state: state,
    reviewVersion: version,
    error: code == null ? null : {'code': code, 'retryable': retryable},
  ),
);

UploadItemPage _items(List<UploadItem> items) =>
    UploadItemPage(items: items, nextAfter: null);

/// A batch list with the batch u-1 alone, counting [counts].
UploadBatchPage _list(Map<String, int> counts) => UploadBatchPage.fromJson({
  'batches': [
    {...batchJson('u-1'), 'state_counts': counts},
  ],
  'next_after': null,
});

void _pickedAgainTests() {
  group('a file picked again', () {
    test('a file picked again after the server forgot its upload ends as '
        'expired, not as failed', () async {
      final h = await _harness();
      final files = await _add(h, ['abc', 'abcd']);
      files.forEach(h.deleteFile);
      await h.verify();
      await h.pump();
      h.api.onGetItem = (item) async => throw apiError(
        404,
        item == 'u-2' ? 'upload_item_not_found' : 'upload_batch_not_found',
        retryable: false,
      );

      await h.manager.reselect('u-2', await h.file('copy-a.flac', 'abc'));
      await h.pump();
      await h.manager.reselect('u-3', await h.file('copy-b.flac', 'abcd'));
      await h.pump();

      expect(await h.states(), {'u-2': 'expired', 'u-3': 'expired'});
      expect(h.api.puts, isEmpty);
    });

    test('a picked file of another length is refused without being '
        'read', () async {
      final h = await _harness();
      final files = await _add(h, ['abc']);
      h.deleteFile(files.single);
      await h.verify();
      await h.pump();

      final longer = h.counted(await h.file('longer.flac', 'abcd'));
      expect(
        await h.manager.reselect('u-2', longer),
        ReselectOutcome.differentFile,
      );
      expect(h.contentReads, isEmpty);
    });
  });
}

void _elsewhereTests() {
  group('a change made elsewhere', () {
    test('a file that asks to be picked again follows what the server ended '
        'elsewhere, and only that', () async {
      final visible = ValueNotifier(false);
      final h = await _harness(visible: visible);
      final files = await _add(h, ['a', 'bb', 'ccc']);
      h.deleteFile(files[0]);
      h.writeFile(files[1], 'longer now');
      h.deleteFile(files[2]);
      await h.verify();
      await h.pump();
      expect(await h.states(), {
        'u-2': 'needs_reselect',
        'u-3': 'source_changed',
        'u-4': 'needs_reselect',
      });

      h.api.onListBatches = (_) async =>
          _list({'cancelled': 1, 'expired': 1, 'allocated': 1});
      h.api.onListItems = (_, _) async => _items([
        _item('u-2', 'cancelled'),
        _item('u-3', 'expired'),
        _item('u-4', 'allocated'),
      ]);
      visible.value = true;
      await h.settlePass();

      expect(await h.states(), {
        'u-2': 'cancelled',
        'u-3': 'expired',
        'u-4': 'needs_reselect',
      });
    });

    test('a file waiting for the person whose upload is gone from the server '
        'ends', () async {
      final visible = ValueNotifier(false);
      final h = await _harness(visible: visible);
      final files = await _add(h, ['a', 'bb', 'ccc']);
      h.deleteFile(files[2]);
      await h.verify();
      (await h.api.putEntered(
        itemUuid: 'u-2',
      )).complete(state: 'review_ready', batchUuid: 'u-1');
      (await h.api.putEntered(
        itemUuid: 'u-3',
      )).complete(state: 'duplicate_conflict', batchUuid: 'u-1');
      await h.pump();

      // The server lists no batch, and knows none when asked for this one.
      visible.value = true;
      await h.settlePass();

      expect(await h.states(), {
        'u-2': 'expired',
        'u-3': 'expired',
        'u-4': 'expired',
      });
    });
  });
}

/// The most rows one read of the upload records returned.
class _LargestRead extends QueryInterceptor {
  int rows = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final result = await super.runSelect(executor, statement, args);
    if (statement.contains('upload_intents') && result.length > rows) {
      rows = result.length;
    }
    return result;
  }
}

void _largeBatchTests() {
  test('the files of an upload the server no longer lists are not read to ask '
      'about it, and all end', () async {
    final visible = ValueNotifier(false);
    final read = _LargestRead();
    final h = await _harness(visible: visible, interceptor: read);
    await h.store.insertAll(h.token, [
      for (var i = 0; i < 300; i++)
        NewUploadIntent(
          itemUuid: 'old-$i',
          batchUuid: 'old',
          selectionIndex: i,
          displayName: '$i.flac',
          descriptor: const UploadSourceDescriptor(
            path: '/gone.flac',
            length: 1,
            sha256: 's',
            mtimeMs: 1,
          ),
        ),
    ], state: UploadItemState.needsReselect);
    await h.verify();
    await h.pump();
    final answer = Completer<UploadBatch>();
    h.api.onGetBatch = (_) => answer.future;

    read.rows = 0;
    visible.value = true;
    await turnsUntil(
      () => h.api.calls.contains('getBatch old'),
      reason: 'the server is asked for the batch',
    );
    expect(read.rows, lessThanOrEqualTo(1));

    answer.completeError(
      apiError(404, 'upload_batch_not_found', retryable: false),
    );
    await h.settlePass();
    expect((await h.states()).values.toSet(), {'expired'});
    expect(await h.states(), hasLength(300));
  });

  test(
    'batches beyond the first page are asked about at a later listing',
    () async {
      final visible = ValueNotifier(false);
      final h = await _harness(visible: visible);
      await h.store.insertAll(h.token, [
        for (var i = 0; i < 150; i++)
          NewUploadIntent(
            itemUuid: 'old-$i',
            batchUuid: 'old-$i',
            selectionIndex: 0,
            displayName: '$i.flac',
            descriptor: const UploadSourceDescriptor(
              path: '/gone.flac',
              length: 1,
              sha256: 's',
              mtimeMs: 1,
            ),
          ),
      ], state: UploadItemState.needsReselect);
      await h.verify();
      await h.pump();
      // The server still has them, so the first page stays as it is.
      h.api.onGetBatch = (batch) async =>
          UploadBatch.fromJson(batchJson(batch));
      Set<String> asked() => {
        for (final call in h.api.calls)
          if (call.startsWith('getBatch ')) call,
      };

      visible.value = true;
      await h.settlePass();
      expect(asked(), hasLength(100));
      visible.value = false;
      visible.value = true;
      await h.settlePass();
      expect(asked(), hasLength(150));
    },
  );
}

void _readRaceTests() {
  group('status reads', () {
    test('a transfer that ends while its batch is read does not leave the file '
        'at checking', () async {
      final visible = ValueNotifier(false);
      final h = await _harness(visible: visible);
      await _add(h, ['a', 'bb']);
      await h.verify();
      final first = await h.api.putEntered(itemUuid: 'u-2');
      final second = await h.api.putEntered(itemUuid: 'u-3');
      first.complete(batchUuid: 'u-1');
      await h.pump();

      // The server is done with both files by the time the list is read.
      h.api.onListBatches = (_) async => _list({'review_ready': 2});
      final ready = _items([
        _item('u-2', 'review_ready'),
        _item('u-3', 'review_ready'),
      ]);
      final secondRead = Completer<void>();
      final held = Completer<UploadItemPage>();
      var reads = 0;
      h.api.onListItems = (_, _) {
        reads++;
        // The first read is the page entry's, the second the poll's.
        if (reads == 1) {
          return Future.value(
            _items([_item('u-2', 'validating'), _item('u-3', 'receiving')]),
          );
        }
        if (reads == 2) {
          secondRead.complete();
          return held.future;
        }
        return Future.value(ready);
      };
      visible.value = true;
      await secondRead.future;
      second.complete(batchUuid: 'u-1');
      await h.store
          .watchStateCounts(h.token)
          .firstWhere((counts) => counts[UploadItemState.validating] == 2);
      held.complete(ready);
      await h.settlePass();

      h.timers.fire(UploadPolling.visibleInterval);
      await h.settlePass();

      expect(await h.states(), {'u-2': 'review_ready', 'u-3': 'review_ready'});
    });

    test('a slot that waits for the busy server does not hold back the status '
        'reads after a failed one', () async {
      final visible = ValueNotifier(false);
      final h = await _harness(visible: visible, slots: 1);
      await _add(h, ['a', 'bb']);
      await h.verify();
      (await h.api.putEntered(itemUuid: 'u-2')).complete(batchUuid: 'u-1');
      (await h.api.putEntered(itemUuid: 'u-3')).fail(
        apiError(503, 'upload_slots_busy', retryable: true, retryAfterS: 300),
      );
      await h.pump();

      var isReachable = false;
      h.api.onListBatches = (_) async {
        if (!isReachable) {
          throw NetworkException('unreachable', attemptsMade: 1);
        }
        return _list({'review_ready': 1, 'allocated': 1});
      };
      h.api.onListItems = (_, _) async =>
          _items([_item('u-2', 'review_ready'), _item('u-3', 'allocated')]);
      visible.value = true;
      await h.settlePass();
      isReachable = true;
      // Everything due before the busy slot's five minutes are over.
      for (final timer in h.timers.active) {
        if (timer.duration < const Duration(minutes: 5)) timer.fire();
      }
      await h.settlePass();

      expect((await h.states())['u-2'], 'review_ready');

      h.clock.advance(const Duration(minutes: 5));
      h.timers.fire(const Duration(minutes: 5));
      await h.api.putEntered(itemUuid: 'u-3', count: 2);
    });
  });
}

void _retryTests() {
  group('a Retry', () {
    /// One file, `failed` in a way the server calls retryable.
    Future<UploadHarness> failed({ValueListenable<bool>? visible}) async {
      final h = await _harness(visible: visible);
      await _add(h, ['abc']);
      await h.verify();
      (await h.api.putEntered(itemUuid: 'u-2')).complete(
        state: 'failed',
        batchUuid: 'u-1',
        error: {'code': 'probe_timeout', 'retryable': true},
      );
      await h.pump();
      return h;
    }

    test('a second Retry after a lost answer finds the file being checked and '
        'is accepted', () async {
      final h = await failed();
      var state = 'failed';
      h.api.onGetItem = (item) async => _item(item, state, version: 1);
      h.api.onRetry = (_, _) async {
        state = 'validating';
        throw NetworkException('lost', attemptsMade: 1);
      };
      await expectLater(
        h.manager.retry('u-2'),
        throwsA(isA<NetworkException>()),
      );
      h.api.onRetry = (_, _) async =>
          throw apiError(409, 'upload_item_not_retryable', retryable: false);

      expect(await h.manager.retry('u-2'), RetryOutcome.accepted);
      expect(await h.states(), {'u-2': 'validating'});
    });

    test('a second Retry after a lost answer accepts a file the server has '
        'already checked', () async {
      final h = await failed();
      h.api.onGetItem = (item) async => _item(item, 'review_ready', version: 1);
      h.api.onRetry = (_, _) async =>
          throw apiError(409, 'upload_item_not_retryable', retryable: false);

      expect(await h.manager.retry('u-2'), RetryOutcome.accepted);
      expect(await h.states(), {'u-2': 'review_ready'});
    });

    test('a refused Retry is not offered again, whatever a later listing says '
        'of the failed file', () async {
      final visible = ValueNotifier(false);
      final h = await failed(visible: visible);
      const code = 'probe_timeout';
      h.api.onGetItem = (item) async => _item(item, 'failed', code: code);
      h.api.onRetry = (_, _) async =>
          throw apiError(409, 'upload_item_not_retryable', retryable: false);
      Future<bool> offered() async => (await h.overviewRow()).offersRetry;
      expect(await offered(), isTrue);

      await h.manager.retry('u-2');
      expect(await offered(), isFalse);

      // The listing goes on calling the failed file retryable.
      h.api.onListBatches = (_) async => _list({'failed': 2});
      h.api.onListItems = (_, _) async =>
          _items([_item('u-2', 'failed', code: code)]);
      visible.value = true;
      await h.settlePass();
      expect(await offered(), isFalse);
      expect((await h.overviewRow()).detailText, "This file can't be retried.");
    });
  });
}

void _reattachTests() {
  group('picking during the server check', () {
    test('files picked while the server is being checked still ask about the '
        'earlier upload', () async {
      final h = await _harness();
      await h.manager.quiesce();
      h.reattach = IntentReattachLookup(
        intents: h.store,
        bindingToken: () async => h.token,
      );
      h.manager = h.build();
      final file = await h.file('a.flac', 'abc');
      await h.store.insertAll(h.token, [
        NewUploadIntent(
          itemUuid: 'old-0',
          batchUuid: 'old',
          selectionIndex: 0,
          displayName: file.displayName,
          descriptor: await UploadSourceDescriptor.of(file),
        ),
      ], state: UploadItemState.needsReselect);
      h.api.onListItems = (_, _) async => _items([
        UploadItem.fromJson(
          itemJson('old-0', batchUuid: 'old', state: 'expired'),
        ),
      ]);

      final adding = h.manager.addFiles([file]);
      await turnsUntil(
        () => h.api.calls.contains('listItems old'),
        reason: 'the server is asked for the earlier upload',
      );
      await h.verify();
      final result = await adding;

      expect(result.leftOut, isEmpty);
      expect((await h.states())['old-0'], 'expired');
    });
  });
}

void main() {
  _pickedAgainTests();
  _elsewhereTests();
  _largeBatchTests();
  _readRaceTests();
  _retryTests();
  _reattachTests();
}
