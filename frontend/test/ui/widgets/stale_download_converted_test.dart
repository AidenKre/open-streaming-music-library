import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/ui/widgets/stale_downloads_banner.dart';

void main() {
  _convertedTests();
}

TrackUI _kept({
  required String codec,
  required double kbps,
  String? quality = '192',
  int? bytes,
}) => TrackUI(
  uuidId: 'x',
  createdAt: 0,
  lastUpdated: 0,
  revision: 1,
  codec: codec,
  duration: 1,
  bitrateKbps: kbps,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
  downloadedQuality: quality,
  downloadedCodec: 'aac',
  downloadedBitrateKbps: 192,
  fileSizeBytes: bytes,
);

void _convertedTests() {
  test('of a download that the server converted, the row says only that the '
      'track changed and what the file here is', () {
    // The server may have converted its own file since: that tells nothing of
    // the audio.
    expect(
      staleDownloadDiffLabel(
        _kept(codec: 'mp3', kbps: 320, bytes: 1536 * 1024),
      ),
      'The track changed on the server. Your download: aac, 192 kbps, 1.5 MB',
    );
    // The same codec and bitrate, of a file that may be a converted one.
    expect(
      staleDownloadDiffLabel(_kept(codec: 'aac', kbps: 192, quality: null)),
      'The track changed on the server. Your download: aac, 192 kbps',
    );
    // The server would send its own file now, which is known to be another.
    expect(
      staleDownloadDiffLabel(_kept(codec: 'mp3', kbps: 128)),
      'Your download: aac, 192 kbps  →  Server: mp3, 128 kbps',
    );
  });

  test('a changed download that the server converted for its quality is not '
      'said to have other audio', () {
    expect(
      staleDownloadDiffLabel(_kept(codec: 'flac', kbps: 900)),
      'The track changed on the server. Your download: aac, 192 kbps',
    );
  });
}
