import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/uploads/upload_status_text.dart';

import '../../helpers/fake_uploads_api.dart';
import '../../helpers/upload_manager_harness.dart';

void main() {
  _namedWait();
}

void _namedWait() {
  group('a server that cannot store a file', () {
    late UploadHarness h;

    setUp(() async {
      h = await UploadHarness.create();
      h.feature = const AdvertisedFeature(
        UploadsFeature(version: 1, limits: UploadLimits(receivesPerDevice: 2)),
        fromCache: false,
      );
      await h.verify();
    });
    tearDown(() => h.dispose());

    test('is sent the file again only after its named wait, while another '
        'file it may not store says so and a third succeeds', () async {
      await h.manager.addFiles([
        await h.file('a.flac', 'abc'),
        await h.file('b.flac', 'abcd'),
        await h.file('c.flac', 'abcde'),
      ]);
      await h.pump();
      final [full, refused] = h.api.openPuts;

      full.fail(
        apiError(
          507,
          'insufficient_storage',
          retryable: true,
          retryAfterS: 300,
        ),
      );
      await h.pump();
      refused.fail(apiError(500, 'permission_refused', retryable: false));
      await h.pump();
      h.api.openPuts.single.complete();
      await h.pump();

      final row = (await h.intents()).singleWhere(
        (i) => i['item_uuid'] == refused.itemUuid,
      );
      expect(
        uploadDetailText(
          UploadItemState.of(row['last_state']! as String),
          errorCode: row['last_error_code'] as String?,
        ),
        "The server doesn't have permission to store this music. The server's "
        'admin needs to fix it.',
      );

      int sends() =>
          h.api.puts.where((p) => p.itemUuid == full.itemUuid).length;
      h.clock.advance(const Duration(seconds: 299));
      h.timers.fire();
      await h.pump();
      expect(sends(), 1);

      h.clock.advance(const Duration(seconds: 1));
      h.timers.fire();
      await h.pump();
      expect(sends(), 2);
    });
  });
}
