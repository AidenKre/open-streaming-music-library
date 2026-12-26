import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/client_track_dto.dart';

ClientTrackDto _read(Map<String, Object?> facts) => ClientTrackDto.fromJson({
  'uuid_id': 'u1',
  'created_at': 1,
  'last_updated': 1,
  'revision': 1,
  'metadata': <String, Object?>{},
  ...facts,
});

void main() {
  group('ClientTrackDto.fromJson', () {
    test('a size and a bit depth that are missing or null are unknown', () {
      final sizeOnly = _read({'master_size': 4096});
      expect(sizeOnly.masterSizeBytes, 4096);
      expect(sizeOnly.bitDepth, isNull);

      final depthOnly = _read({'master_size': null, 'bits_per_sample': 24});
      expect(depthOnly.masterSizeBytes, isNull);
      expect(depthOnly.bitDepth, 24);
    });

    for (final key in ['master_size', 'bits_per_sample', 'file_version']) {
      test('$key: a string or a fraction is malformed', () {
        expect(() => _read({key: '24'}), throwsFormatException);
        expect(() => _read({key: 24.5}), throwsFormatException);
      });
    }
  });
}
