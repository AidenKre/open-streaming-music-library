import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_state.dart';

void main() {
  _lengthTest();
}

TrackUI _track(String uuid, {required double? seconds}) => TrackUI(
  uuidId: uuid,
  createdAt: 0,
  lastUpdated: 0,
  revision: 1,
  duration: seconds,
  bitrateKbps: null,
  sampleRateHz: null,
  channels: null,
  hasAlbumArt: false,
);

void _lengthTest() {
  test('the length is the measured one, else that of the playing track in the '
      'library, else unknown', () {
    const none = PlaybackSlice();
    expect(none.duration, isNull);

    final playing = none.copyWith(currentTrack: _track('a', seconds: 200));
    expect(playing.duration, const Duration(seconds: 200));
    expect(
      playing.copyWith(measuredDuration: const Duration(seconds: 198)).duration,
      const Duration(seconds: 198),
    );

    Duration? lengthOnceAt(TrackUI track) =>
        playing.copyWith(currentTrack: track).duration;
    expect(
      lengthOnceAt(_track('b', seconds: 61.5)),
      const Duration(milliseconds: 61500),
    );
    expect(lengthOnceAt(_track('c', seconds: null)), isNull);
  });
}
