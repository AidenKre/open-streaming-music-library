import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/activity_fakes.dart';

/// Two files that failed here and 40 whose bytes another device has.
UploadsOverview _overview({
  required bool offline,
  required bool seenSending,
  int failed = 2,
}) => UploadsOverview.of(
  availability: offline
      ? UploadsAvailability.offline
      : UploadsAvailability.available,
  otherDeviceSending: {if (seenSending) 'elsewhere'},
  topLevelCounts: {
    SameStateUploads(UploadItemState.failed): failed,
    const OtherDeviceUploads('elsewhere'): 40,
  },
);

void _connectionTests() {
  test('the closed banner of 2 failed uploads stays closed while the '
      'connection goes and comes back, whatever another device sends, and is '
      'back with a third', () async {
    final feed = FakedActivityFeed();
    Future<(String, bool)> after(UploadsOverview overview) async {
      feed.uploads = overview;
      final item = (await feed.items()).single;
      return (item.title, item.dismissedFromBanner);
    }

    const title = '2 uploads need attention';
    expect(await after(_overview(offline: false, seenSending: true)), (
      title,
      false,
    ));
    feed.closeBanner('upload:attention');

    for (final (offline, seenSending) in [
      (true, true),
      (true, false),
      // Online again, before the server's list was read.
      (false, false),
      (false, true),
    ]) {
      expect(
        await after(_overview(offline: offline, seenSending: seenSending)),
        (title, true),
        reason: 'offline: $offline, seen sending: $seenSending',
      );
    }
    expect(
      await after(_overview(offline: false, seenSending: true, failed: 3)),
      ('3 uploads need attention', false),
    );
  });
}

void main() {
  _connectionTests();
}
