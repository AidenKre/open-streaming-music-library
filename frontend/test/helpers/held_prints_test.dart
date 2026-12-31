import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/character_masks.dart';
import 'package:frontend/ui/design/cover_print_job.dart';

import 'held_prints.dart';

/// A job in new bytes each time, so that only their values can be the same.
CoverPrintJob _job({
  int pixel = 0,
  int ink = 0,
  int width = 36,
  (int, int) pictureShape = (2, 1),
  (int, int) maskShape = (2, 1),
  int seed = 1,
  Color text = const Color(0xFF000001),
}) => CoverPrintJob(
  picture: (
    rgba: Uint8List.fromList([pixel, 0, 0, 255, pixel, 0, 0, 255]),
    width: pictureShape.$1,
    height: pictureShape.$2,
  ),
  size: (width: width, columns: 12),
  masks: CharacterMasks(
    characters: const [('a', 400)],
    width: maskShape.$1,
    height: maskShape.$2,
    ink: Uint8List.fromList([ink, ink]),
  ),
  inks: (
    text: text,
    first: const Color(0xFF000002),
    second: const Color(0xFF000003),
  ),
  seed: seed,
);

void main() {
  _printHereTests();
}

void _printHereTests() {
  test('a print is made once for all that is the same, and anew when any part '
      'of it or the drawing differs', () async {
    var drawn = 0;
    Uint8List first(CoverPrintJob job) => Uint8List.fromList([1, ++drawn]);
    Uint8List second(CoverPrintJob job) => Uint8List.fromList([2, ++drawn]);

    expect(await printHere(first, _job()), [1, 1]);
    expect(await printHere(first, _job()), [1, 1]);
    expect(await printHere(first, _job(pixel: 9)), [1, 2]);
    expect(await printHere(first, _job(ink: 9)), [1, 3]);
    expect(await printHere(first, _job(width: 40)), [1, 4]);
    expect(await printHere(first, _job(seed: 2)), [1, 5]);
    expect(await printHere(first, _job(text: const Color(0xFF000009))), [1, 6]);
    expect(await printHere(second, _job()), [2, 7]);
    expect(await printHere(first, _job(pictureShape: (1, 2))), [1, 8]);
    expect(await printHere(first, _job(maskShape: (1, 2))), [1, 9]);
    // Those made before are still there.
    expect(await printHere(first, _job(pixel: 9)), [1, 2]);
  });
}
