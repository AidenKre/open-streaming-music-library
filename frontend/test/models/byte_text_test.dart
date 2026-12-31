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

  _briefTests();
  _briefMegabyteTests();
}

void _briefMegabyteTests() {
  test('a size below 10 MB told briefly has one place after the point, also '
      'when that is 0, and no other unit has a 0 there', () {
    expect(
      [
        for (final bytes in const [
          7000000,
          7400000,
          7049999,
          999500,
          9949999,
          9950000,
          7000,
          7000000000,
        ])
          formatBytesBriefly(bytes),
      ],
      [
        '7.0 MB',
        '7.4 MB',
        '7.0 MB',
        '1.0 MB',
        '9.9 MB',
        '10 MB',
        '7 KB',
        '7 GB',
      ],
    );
  });
}

void _briefTests() {
  test('a size told briefly is a number of bytes up to 999', () {
    expect(
      [
        for (final bytes in const [0, 1, 999, 1000]) formatBytesBriefly(bytes),
      ],
      ['0 bytes', '1 byte', '999 bytes', '1 KB'],
    );
  });

  for (final (bytes, text) in [
    (1023, '1 KB'),
    (1500000, '1.5 MB'),
    // Rounded up to the next whole number, and to the next unit.
    (9990000, '10 MB'),
    (999499999, '999 MB'),
    (999500000, '1 GB'),
    (352400000, '352 MB'),
    (11250000000, '11 GB'),
    // As the makers of phones and disks count them.
    (128000000000, '128 GB'),
    (2000000000000, '2 TB'),
    (1234000000000000, '1,234 TB'),
  ]) {
    test('$bytes bytes told briefly read "$text", as in the settings of the '
        'device', () {
      expect(formatBytesBriefly(bytes), text);
    });
  }
}
