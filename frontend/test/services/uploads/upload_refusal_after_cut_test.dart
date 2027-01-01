// A file whose first send was cut off keeps `upload_interrupted` as its error
// on the server, which is not why a later send was refused.
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_item_state.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/upload_manager_harness.dart';

const _cutOff = {'code': 'upload_interrupted', 'retryable': true};

/// The person opens the Uploads page, where the server lists the one item
/// `u-2` of the batch `u-1` as cancelled, still with its old error.
Future<void> _openUploads(UploadHarness h, ValueNotifier<bool> visible) async {
  h.api.onListBatches = (_) async => UploadBatchPage.fromJson({
    'batches': [
      {
        ...batchJson('u-1'),
        'state_counts': {'cancelled': 1},
      },
    ],
    'next_after': null,
  });
  h.api.onListItems = (batch, _) async => UploadItemPage.fromJson({
    'items': [
      itemJson('u-2', batchUuid: batch, state: 'cancelled', error: _cutOff),
    ],
    'next_after': null,
  });
  visible.value = true;
  await h.settlePass();
  expect(h.api.calls, contains('listItems u-1'));
}

void _refusalTests() {
  for (final (status, code) in [
    (413, 'storage_limit_exceeded'),
    (403, 'permission_refused'),
  ]) {
    test('a file cut off once and then refused with $code keeps that as its '
        'reason, also once the Uploads page was opened', () async {
      final visible = ValueNotifier(false);
      final h = await UploadHarness.create(visible: visible);
      addTearDown(h.dispose);
      await h.verify();
      await h.manager.addFiles([await h.file('a.flac', 'abc')]);
      h.api.onGetItem = (item) async =>
          UploadItem.fromJson(itemJson(item, batchUuid: 'u-1', error: _cutOff));
      final first = await h.api.putEntered();
      final interrupted = h.store
          .watchPage(h.token, offset: 0, limit: 10)
          .firstWhere(
            (rows) => rows.single.lastErrorCode == 'upload_interrupted',
          );
      first.fail(NetworkException('cut off', attemptsMade: 1));
      await interrupted;
      await turnsUntil(
        () => h.timers.active.isNotEmpty,
        reason: 'the file waits to be sent again',
      );
      h.clock.advance(const Duration(minutes: 5));
      h.timers.fire();
      final second = await h.api.putEntered(count: 2);

      final settled = h.store
          .watchPage(h.token, offset: 0, limit: 10)
          .firstWhere((rows) => rows.single.state == UploadItemState.failed);
      second.fail(apiError(status, code, retryable: false));
      expect((await settled).single.lastErrorCode, code);

      await _openUploads(h, visible);
      final row = (await h.store.find(h.token, 'u-2'))!;
      expect((row.state, row.lastErrorCode), (UploadItemState.failed, code));
    });
  }
}

void main() {
  _refusalTests();
}
