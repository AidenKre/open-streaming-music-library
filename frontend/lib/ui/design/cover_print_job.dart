import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'character_masks.dart';

/// The pixels of a picture, row by row, each as red, green, blue and alpha.
typedef PicturePixels = ({Uint8List rgba, int width, int height});

/// How large the print of a cover is: [width] pixels, which is also its height,
/// with [columns] characters in a row.
typedef CoverPrintSize = ({int width, int columns});

/// The print for a cover drawn [width] logical pixels wide. There are a few
/// widths of prints; it is the next one that need not be enlarged, up to the
/// largest. Its characters are counted for the width of the print, so on a
/// small or a large cover, drawn a little smaller than its print, they come out
/// finer.
CoverPrintSize coverPrintSizeFor(double width, {required double pixelRatio}) {
  final drawn = (width * pixelRatio).round();
  final pixels = _widths.firstWhere(
    (width) => width >= drawn,
    orElse: () => _widths.last,
  );
  return (width: pixels, columns: _columnsOf(pixels / pixelRatio));
}

/// Each is about a quarter larger than the one before.
const _widths = [
  64, 80, 100, 128, 160, 200, 256, 320, //
  400, 512, 640, 800, 1024, 1280, 1600, 2048,
];

/// The characters in a row of a cover [width] logical pixels wide: 62, but for
/// a small cover, where they would be too fine, and a large one, where they
/// would be too coarse.
int _columnsOf(double width) {
  final cell = (width / 62).clamp(2.2, 3.6);
  return max(1, (width / cell).round());
}

extension CoverPrintMeasures on CoverPrintSize {
  /// The type size of the characters, in pixels.
  double get characterSize => (width / columns * 1.78 * 2).round() / 2;

  /// The width of the picture the print needs: it reads two places of it for a
  /// character.
  int get pictureWidth => 2 * columns;
}

/// All that a cover is printed from, in plain values an isolate can be sent.
class CoverPrintJob {
  const CoverPrintJob({
    required this.picture,
    required this.size,
    required this.masks,
    required this.paper,
    required this.seed,
  });

  /// Of a picture that is not square the middle is printed.
  final PicturePixels picture;

  final CoverPrintSize size;

  /// Has every one of `coverCharacters`.
  final CharacterMasks masks;

  final Color paper;

  /// Picks the flaws of the print, so that two covers do not have the same.
  final int seed;
}

/// Prints a cover: the pixels of the opaque print, as [PicturePixels] has them.
typedef CoverDrawing = Uint8List Function(CoverPrintJob job);
