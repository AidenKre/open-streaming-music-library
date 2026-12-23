import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/cover_size.dart';

void main() {
  test('thumbnails are 128 and 512 pixels wide', () {
    expect(CoverSize.small.pixels, 128);
    expect(CoverSize.large.pixels, 512);
  });

  test('the small one serves up to its own width, the large one the rest', () {
    for (final width in [1, 96, 128]) {
      expect(CoverSize.forWidth(width), CoverSize.small, reason: '$width');
    }
    for (final width in [129, 512, 1200, null]) {
      expect(CoverSize.forWidth(width), CoverSize.large, reason: '$width');
    }
  });
}
