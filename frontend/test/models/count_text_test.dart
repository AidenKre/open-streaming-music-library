import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/count_text.dart';

void main() {
  group('countText', () {
    test('reads the singular for exactly one', () {
      expect(countText(1, '1 track', 'tracks'), '1 track');
    });

    test('reads a small count without a separator', () {
      expect(countText(999, '1 track', 'tracks'), '999 tracks');
    });

    test('writes a count of 1,000 or more with the thousands separator', () {
      expect(countText(12345, '1 track', 'tracks'), '12,345 tracks');
      expect(
        countText(1500, '1 event held back', 'events held back'),
        '1,500 events held back',
      );
    });
  });
}
