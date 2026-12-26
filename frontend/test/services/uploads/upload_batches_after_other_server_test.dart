import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_polling.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';

void main() {
  test('an open page lists the uploads of the server again at the next read '
      'after another server had answered', () async {
    final visible = ValueNotifier(false);
    final h = await UploadHarness.create(visible: visible);
    addTearDown(h.dispose);
    await h.verify();
    h.api
      ..onListBatches = ((_) async => UploadBatchPage.fromJson({
        'batches': [
          for (final batch in ['b-1', 'b-2'])
            {
              ...batchJson(batch, itemCount: 1),
              'state_counts': {'review_ready': 1},
            },
        ],
        'next_after': null,
      }))
      ..onListItems = ((batch, _) async => UploadItemPage.fromJson({
        'items': [
          itemJson('item-$batch', batchUuid: batch, state: 'review_ready'),
        ],
        'next_after': null,
      }));
    visible.value = true;
    await h.pump();
    expect(h.manager.batches.value.keys, ['b-1', 'b-2']);

    h.api.onCancel = (_) async => throw ServerInstanceChangedException(
      boundInstanceId: 'inst-1',
      servedBy: 'inst-2',
    );
    await h.manager.cancel('item-b-1');
    await h.pump();
    expect(h.manager.batches.value, isEmpty);

    // The own server no longer has the file, so the cancel changes nothing
    // there that would have the list read.
    h.api.onCancel = (_) async => throw apiError(404, 'upload_item_not_found');
    h.manager
      ..resumeAfterBoundServerBack()
      ..request('boundServerBack', bypassBackoff: true);
    await h.pump();
    h.timers.fire(UploadPolling.visibleInterval);
    await h.pump();
    expect(h.manager.batches.value.keys, ['b-1', 'b-2']);
  });
}
