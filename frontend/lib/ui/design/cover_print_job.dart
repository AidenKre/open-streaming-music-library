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
/// largest. Its characters are as large as the drawing has them at its width.
CoverPrintSize coverPrintSizeFor(double width, {required double pixelRatio}) =>
    throw UnimplementedError();

extension CoverPrintMeasures on CoverPrintSize {
  /// The type size of the characters, in pixels.
  double get characterSize => throw UnimplementedError();

  /// The width at which the print reads its picture.
  int get pictureWidth => throw UnimplementedError();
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
