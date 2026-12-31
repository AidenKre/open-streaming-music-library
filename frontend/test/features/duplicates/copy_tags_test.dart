// The copies of the pair on screen in the library on this device.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/track_ui.dart';

import 'duplicates_harness.dart';

TrackUI _track(String uuid, {required int? size}) => TrackUI(
  uuidId: uuid,
  createdAt: 0,
  lastUpdated: 0,
  revision: 1,
  duration: null,
  bitrateKbps: null,
  sampleRateHz: null,
  channels: null,
  hasAlbumArt: false,
  masterSizeBytes: size,
);

void main() {
  test('a copy offers Edit tags and has a size once a sync has brought it, and '
      'opens its own tags', () async {
    final h = await DuplicatesHarness.opened();
    // f1 is a copy of another pair.
    h.library = [_track('f1', size: 1), _track('m2', size: 5000)];
    await h.offers((state) => state.copies['m2']?.track != null);
    expect(h.copies.copies['m1']!.track, isNull);
    h.copyCommands
      ..pressEditTags('m1')
      ..pressEditTags('f1');
    expect(h.destinations, isEmpty);

    final first = _track('m1', size: 4000);
    h.library = [first, _track('m2', size: 5000)];
    await h.offers((state) => state.copies['m1']?.track != null);
    expect(h.copies.copies['m1']!.track!.masterSizeBytes, 4000);
    expect(h.copies.copies['m2']!.track!.masterSizeBytes, 5000);
    h.copyCommands.pressEditTags('m1');
    expect(h.destinations, [OpenGetInfo(TrackScope(first))]);
  });
}
