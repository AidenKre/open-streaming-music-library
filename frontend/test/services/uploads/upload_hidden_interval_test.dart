// The hidden page's batch list is read once at every slow tick of the poll.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/services/uploads/upload_polling.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';

void main() {
  _hiddenIntervalTests();
}

void _hiddenIntervalTests() {
  group('the hidden page\'s batch list', () {
    test('is read at every slow tick, although a read is made sooner after '
        'its tick than the one before', () async {
      final h = await UploadHarness.create();
      addTearDown(h.dispose);
      final api = FakeUploadsApi()
        ..onListBatches = (_) async => UploadBatchPage.fromJson({
          'batches': <Object>[],
          'next_after': null,
        });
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
