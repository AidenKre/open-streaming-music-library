import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/track_ui.dart';

TrackUI _track({String? filePath}) => TrackUI(
  uuidId: 'u1',
  filePath: filePath,
  createdAt: 0,
  lastUpdated: 0,
  revision: 1,
  duration: null,
  bitrateKbps: null,
  sampleRateHz: null,
  channels: null,
  hasAlbumArt: false,
);

void main() {
  group('localPathLabel', () {
    test('gives the local path of a downloaded track', () {
      expect(
        _track(filePath: '/music/Artist/01 Song.flac').localPathLabel,
        '/music/Artist/01 Song.flac',
      );
    });

    test('is a dash for a track with no local file', () {
      expect(_track().localPathLabel, isNull);
    });
  });
}
