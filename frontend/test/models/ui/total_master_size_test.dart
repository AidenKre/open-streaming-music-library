import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/track_ui.dart';

/// Tracks whose files on the server have [sizes]; each has a download of 7
/// bytes on this device.
List<TrackUI> _tracks(List<int?> sizes) => [
  for (final (i, size) in sizes.indexed)
    TrackUI(
      uuidId: 't$i',
      createdAt: 1,
      lastUpdated: 1,
      revision: 1,
      duration: null,
      bitrateKbps: null,
      sampleRateHz: null,
      channels: null,
      hasAlbumArt: false,
      filePath: '/downloads/t$i',
      fileSizeBytes: 7,
      masterSizeBytes: size,
    ),
];

void main() {
  group('totalMasterSizeBytes', () {
    for (final (label, sizes, total) in <(String, List<int?>, int?)>[
      ('adds up the files on the server', [300, 5, 20], 325),
      ('is unknown when one in the middle is unknown', [300, null, 20], null),
      ('is unknown when only the last is unknown', [300, 5, null], null),
      ('is unknown for one unknown track', [null], null),
      ('is 0 for no tracks', [], 0),
    ]) {
      test(label, () => expect(totalMasterSizeBytes(_tracks(sizes)), total));
    }
  });
}
