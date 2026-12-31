import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// The width and height in a PNG's header.
(int, int) pngSize(Uint8List png) {
  expect(png.sublist(0, 8), [137, 80, 78, 71, 13, 10, 26, 10]);
  final data = ByteData.sublistView(png);
  return (data.getUint32(16), data.getUint32(20));
}
