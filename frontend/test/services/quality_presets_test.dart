import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/stream_uris.dart';
import 'package:frontend/services/quality_presets.dart';

void main() {
  _expectedBytesTests();
  _keptAudioTests();
  _losslessTests();
  _usageTests();

  group('isValidQuality', () {
    test('accepts every preset', () {
      for (final q in qualityPresets) {
        expect(isValidQuality(q), isTrue, reason: 'expected $q to be valid');
      }
    });

    test('rejects null and unknown values', () {
      expect(isValidQuality(null), isFalse);
      expect(isValidQuality(''), isFalse);
      expect(isValidQuality('384'), isFalse);
      expect(isValidQuality('original-hifi'), isFalse);
    });
  });

  group('buildTrackStreamUri', () {
    const base = 'http://test.local:9000';

    test('omits the quality query param for the original preset', () {
      final uri = buildTrackStreamUri(base, 'abc', quality: originalQuality);
      expect(uri.queryParameters, isEmpty);
      expect(uri.pathSegments, ['tracks', 'abc', 'stream']);
    });

    test('omits the quality query param when quality is null', () {
      final uri = buildTrackStreamUri(base, 'abc');
      expect(uri.queryParameters, isEmpty);
    });

    test('adds quality query param for transcode presets', () {
      for (final preset in qualityPresets.where((q) => q != originalQuality)) {
        final uri = buildTrackStreamUri(base, 'abc', quality: preset);
        expect(
          uri.queryParameters['quality'],
          preset,
          reason: 'expected quality=$preset in query',
        );
      }
    });

    test('preserves any base path on the API URL', () {
      final uri = buildTrackStreamUri(
        'http://test.local:9000/api/v2',
        'xyz',
        quality: '256',
      );
      expect(uri.pathSegments, ['api', 'v2', 'tracks', 'xyz', 'stream']);
      expect(uri.queryParameters['quality'], '256');
    });
  });
}

void _expectedBytesTests() {
  test('a download takes the size on the server for Original, else its bitrate '
      'times its length, and is unknown without the value it needs', () {
    for (final (quality, duration, masterSizeBytes, bytes) in const [
      ('original', 200.0, 9000000, 9000000),
      ('original', null, 9000000, 9000000),
      ('original', 200.0, null, null),
      ('192', 200.0, 9000000, 4800000),
      ('128', 200.5, null, 3208000),
      ('192', null, 9000000, null),
    ]) {
      expect(
        expectedDownloadBytes(
          quality: quality,
          duration: duration,
          masterSizeBytes: masterSizeBytes,
          masterCodec: null,
          masterBitrateKbps: null,
        ),
        bytes,
        reason: '$quality, $duration s, $masterSizeBytes bytes',
      );
    }
  });

  test('a preset that the bitrate of the original is not above takes the size '
      'of the original', () {
    for (final (quality, kbps, masterSizeBytes, bytes) in const [
      ('320', 128.0, 3840000, 3840000),
      // The server compares without the fraction.
      ('320', 320.9, 9700000, 9700000),
      ('320', 321.0, 9700000, 9600000),
      ('128', 192.0, 5760000, 3840000),
      ('320', null, 3840000, 9600000),
      // What the server takes for not known.
      ('320', 0.0, 3840000, 9600000),
      ('320', 128.0, null, null),
    ]) {
      expect(
        expectedDownloadBytes(
          quality: quality,
          duration: 240,
          masterSizeBytes: masterSizeBytes,
          masterCodec: 'mp3',
          masterBitrateKbps: kbps,
        ),
        bytes,
        reason: '$quality of $kbps kbps, $masterSizeBytes bytes',
      );
    }
  });
}

void _losslessTests() {
  test('a preset converts a lossless file of any bitrate, so a download is not '
      'the size of the original', () {
    for (final (codec, bytes) in const [
      ('alac', 2400000),
      ('flac', 2400000),
      ('pcm_u8', 2400000),
      ('mp3', 2250000),
      ('aac', 2250000),
      (null, 2250000),
    ]) {
      expect(
        expectedDownloadBytes(
          quality: '320',
          duration: 60,
          masterSizeBytes: 2250000,
          masterCodec: codec,
          masterBitrateKbps: 300,
        ),
        bytes,
        reason: '$codec',
      );
    }
  });

  test('a file converted from a lossless one of a low bitrate stays current '
      'until the audio changes', () {
    expect(
      isKeptAudioCurrent(_kept('320', ('aac', 320), ('alac', 300.0))),
      isTrue,
    );
    expect(
      isKeptAudioCurrent(_kept('320', ('alac', 300), ('aac', 300.0))),
      isFalse,
    );
  });
}

/// A track with a downloaded file, beside the original on the server.
TrackUI _kept(
  String? quality,
  (String?, int?) file,
  (String?, double?) master,
) => TrackUI(
  uuidId: 'a',
  createdAt: 0,
  lastUpdated: 0,
  revision: 1,
  duration: 240,
  codec: master.$1,
  bitrateKbps: master.$2,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
  downloadedQuality: quality,
  downloadedCodec: file.$1,
  downloadedBitrateKbps: file.$2,
);

void _keptAudioTests() {
  test('a kept file has other audio only when the server would send another '
      'codec or bitrate for its quality', () {
    for (final (quality, file, master, isCurrent) in const [
      ('192', ('aac', 192), ('flac', 900.0), true),
      ('192', ('aac', 192), ('mp3', 320.0), true),
      ('192', ('aac', 192), ('flac', null), true),
      // The server would now send the original.
      ('192', ('aac', 192), ('mp3', 128.0), false),
      ('320', ('aac', 320), ('mp3', 320.0), false),
      ('320', ('aac', 320), ('aac', 320.0), true),
      // The original was sent, and would now be converted.
      ('192', ('mp3', 160), ('flac', 900.0), false),
      ('192', ('mp3', 192), ('flac', 900.0), false),
      ('192', ('aac', 160), ('flac', 900.0), false),
      ('192', ('mp3', 160), ('mp3', 160.4), true),
      ('192', ('aac', null), ('flac', 900.0), false),
      ('original', ('aac', 192), ('flac', 900.0), false),
      ('original', ('mp3', 192), ('mp3', 320.0), false),
      ('original', ('flac', 900), ('flac', 850.0), false),
      ('original', ('flac', 900), ('flac', 900.6), true),
      (null, ('aac', 192), ('flac', 900.0), false),
    ]) {
      expect(
        isKeptAudioCurrent(_kept(quality, file, master)),
        isCurrent,
        reason: '$quality: $file here, $master on the server',
      );
    }
  });
}

void _usageTests() {
  test('each quality says what it uses in an hour, in round megabytes', () {
    expect(
      {
        for (final quality in qualityPresets)
          quality: (
            qualityUsage(quality),
            qualityUsage(quality, isBrief: true),
          ),
      },
      const {
        'original': ('As is · about 430 MB an hour', 'As is · 430 MB an hour'),
        '320': ('AAC · about 144 MB an hour', 'AAC · 144 MB an hour'),
        '256': ('AAC · about 115 MB an hour', 'AAC · 115 MB an hour'),
        '192': ('AAC · about 86 MB an hour', 'AAC · 86 MB an hour'),
        '128': ('AAC · about 58 MB an hour', 'AAC · 58 MB an hour'),
      },
    );
  });
}
