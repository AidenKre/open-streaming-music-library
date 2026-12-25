import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/cover_size.dart';

void main() {
  test('thumbnails are 128 and 512 pixels wide', () {
    expect(CoverSize.small.pixels, 128);
    expect(CoverSize.large.pixels, 512);
  });

  test('each serves up to its own width; beyond the large one it is the '
      'original', () {
    for (final width in [1, 96, 128]) {
      expect(CoverSize.forWidth(width), CoverSize.small, reason: '$width');
    }
    for (final width in [129, 512, null]) {
      expect(CoverSize.forWidth(width), CoverSize.large, reason: '$width');
    }
    for (final width in [513, 1062]) {
      expect(CoverSize.forWidth(width), isNull, reason: '$width');
    }
  });
}
