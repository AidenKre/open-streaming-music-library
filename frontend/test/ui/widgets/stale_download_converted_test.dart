import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/ui/widgets/stale_downloads_banner.dart';

void main() {
  _convertedTests();
}

void _convertedTests() {
  test('a changed download that the server converted for its quality is not '
      'said to have other audio', () {
    expect(
      staleDownloadDiffLabel(
        TrackUI(
          uuidId: 'x',
          createdAt: 0,
          lastUpdated: 0,
          codec: 'flac',
          duration: 1,
          bitrateKbps: 900,
          sampleRateHz: 44100,
          channels: 2,
          hasAlbumArt: false,
          downloadedQuality: '192',
          downloadedCodec: 'aac',
          downloadedBitrateKbps: 192,
        ),
      ),
      'Audio unchanged — tags or artwork updated',
    );
  });
}
