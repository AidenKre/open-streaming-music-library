import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/stream_uris.dart';
import 'package:frontend/services/quality_presets.dart';

void main() {
  _expectedBytesTests();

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
        ),
        bytes,
        reason: '$quality, $duration s, $masterSizeBytes bytes',
      );
    }
  });
}
