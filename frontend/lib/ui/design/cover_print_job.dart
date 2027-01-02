import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'character_masks.dart';
import 'tokens.dart';

/// What a cover is printed on, in the light theme too: a cover looks the same
/// in both.
final Color coverPaper = OsmlTokens.dark.color(.background);

/// The pixels of a picture, row by row, each as red, green, blue and alpha. The
/// colours of a pixel that is partly clear are multiplied by its alpha.
typedef PicturePixels = ({Uint8List rgba, int width, int height});

/// How large the print of a cover is: [width] pixels, which is also its height,
/// with [columns] characters in a row.
typedef CoverPrintSize = ({int width, int columns});

/// The colours of a print that does not have those of the picture: [text] for a
/// part without much colour, [first] for a green or blue one and [second] for a
/// red or yellow one.
typedef CoverInks = ({Color text, Color first, Color second});

/// The width in physical pixels to decode or print a cover at that is drawn
/// [width] logical pixels wide. There are a few such widths; it is the next one
/// that need not be enlarged, up to the largest.
int coverPixelsFor(double width, {required double pixelRatio}) {
  final drawn = (width * pixelRatio).round();
  return _widths.firstWhere(
    (width) => width >= drawn,
    orElse: () => _widths.last,
  );
}

/// The print for a cover drawn [width] logical pixels wide, of
/// [coverPixelsFor]. A print is shown at its own width or up to an eighth
/// smaller, so its characters are counted for a width between the two. They
/// come out as large as they should be, give or take a tenth.
CoverPrintSize coverPrintSizeFor(double width, {required double pixelRatio}) {
  final pixels = coverPixelsFor(width, pixelRatio: pixelRatio);
  return (width: pixels, columns: _columnsOf(0.94 * pixels / pixelRatio));
}

/// Each is about an eighth larger than the one before.
const _widths = [
  36, 40, 45, 50, 57, //
  64, 72, 80, 90, 100, 114, 128, 144, 160, 180, 200, 228, 256, 288, 320, 360, //
  400, 456, 512, 576, 640, 720, 800, 912, 1024, 1152, 1280, 1440, 1600, 1824, //
  2048,
];

/// The characters in a row of a cover [width] logical pixels wide: 62, but for
/// a small cover, where they would be too fine, and a large one, where they
/// would be too coarse. The measures are from the approved drawing: see
/// tokens.dart.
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
    required this.inks,
    required this.seed,
  });

  /// Of a picture that is not square the middle is printed.
  final PicturePixels picture;

  final CoverPrintSize size;

  /// Has every one of `coverCharacters`.
  final CharacterMasks masks;

  final CoverInks inks;

  /// Picks the flaws of the print, so that two covers do not have the same.
  final int seed;
}

/// Prints a cover: the pixels of the ink, as [PicturePixels] has them. They are
/// clear where the paper is bare.
typedef CoverDrawing = Uint8List Function(CoverPrintJob job);
