// Every icon file has the pixel size its Contents.json entry names and no
// transparency, which the App Store refuses.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

const _sets = [
  'ios/Runner/Assets.xcassets/AppIcon.appiconset',
  'macos/Runner/Assets.xcassets/AppIcon.appiconset',
];

List<String> _chunkTypes(ByteData data) {
  final types = <String>[];
  for (var at = 8; at < data.lengthInBytes; at += data.getUint32(at) + 12) {
    types.add(String.fromCharCodes(data.buffer.asUint8List(at + 4, 4)));
  }
  return types;
}

void main() {
  for (final set in _sets) {
    test('$set has every icon at its size and opaque', () {
      final contents =
          jsonDecode(File('$set/Contents.json').readAsStringSync())
              as Map<String, dynamic>;
      final images = (contents['images'] as List).cast<Map<String, dynamic>>();
      expect(images, isNotEmpty);

      for (final image in images) {
        final name = image['filename'] as String;
        final scale = int.parse((image['scale'] as String).split('x').first);
        final size = (image['size'] as String)
            .split('x')
            .map((side) => (double.parse(side) * scale).round())
            .toList();
        final data = ByteData.sublistView(File('$set/$name').readAsBytesSync());

        expect(_chunkTypes(data).first, 'IHDR', reason: name);
        expect([data.getUint32(16), data.getUint32(20)], size, reason: name);
        // Colour types 4 and 6 carry alpha; tRNS adds it to the others.
        expect(data.getUint8(25), isNot(anyOf(4, 6)), reason: name);
        expect(_chunkTypes(data), isNot(contains('tRNS')), reason: name);
      }
    });
  }
}
