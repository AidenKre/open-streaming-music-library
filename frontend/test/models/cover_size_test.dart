import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/cover_size.dart';

void main() {
  test('thumbnails are 128 and 512 pixels wide', () {
    expect(CoverSize.small.pixels, 128);
    expect(CoverSize.large.pixels, 512);
  });

  test('the small one is never enlarged, the large one by up to a quarter; '
      'beyond that it is the original', () {
    for (final width in [1, 96, 128]) {
      expect(CoverSize.forWidth(width), CoverSize.small, reason: '$width');
    }
    for (final width in [129, 512, 513, 640, null]) {
      expect(CoverSize.forWidth(width), CoverSize.large, reason: '$width');
    }
    for (final width in [641, 1062]) {
      expect(CoverSize.forWidth(width), isNull, reason: '$width');
    }
  });
}
