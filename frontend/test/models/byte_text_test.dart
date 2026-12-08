// The one byte formatter. The same five values are pinned on the server
// side (`backend/tests/test_byte_sizes.py`), so a sentence the server writes
// reads like the app's.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/byte_text.dart';

void main() {
  test('formatBytes writes the five values the server test pins', () {
    expect(formatBytes(0), '0 bytes');
    expect(formatBytes(1023), '1,023 bytes');
    expect(formatBytes(1536), '1.5 KB');
    expect(formatBytes(5 * 1024 * 1024 * 1024), '5.00 GB');
    expect(
      formatBytes((1.25 * 1024 * 1024 * 1024 * 1024).toInt()),
      '1280.00 GB',
    );
  });

  test('a size under 1 KB is a number of bytes', () {
    expect(formatBytes(1), '1 byte');
    expect(formatBytes(40), '40 bytes');
    expect(formatBytes(1024), '1.0 KB');
  });
}
