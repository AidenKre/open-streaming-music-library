import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/ui/album_file_facts.dart';

void main() {
  test('file facts that differ in one value are not equal', () {
    AlbumFileFacts facts({String? codec = 'flac', int? size = 350}) =>
        AlbumFileFacts(codec: codec, masterSizeBytes: size);

    expect(facts(), facts());
    for (final other in [
      facts(codec: 'mp3'),
      facts(codec: null),
      facts(size: 351),
      facts(size: null),
    ]) {
      expect(other, isNot(facts()));
    }
  });
}
