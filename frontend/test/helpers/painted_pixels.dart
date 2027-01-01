import 'dart:typed_data';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// The pixels of a picture, or those a [RepaintBoundary] painted. Every [Rect]
/// is in logical pixels, and what lies outside of the picture is left out.
class PaintedPixels {
  /// [bytes] are the pixels row by row, each as red, green, blue and alpha, one
  /// to a logical pixel.
  PaintedPixels(Uint8List bytes, {required int width, required int height})
    : this._(bytes, width, height, 1);

  PaintedPixels._(this._bytes, this._width, this._height, this._ratio);

  /// Reads what the first [RepaintBoundary] in [finder] shows, at the pixel
  /// ratio of the view.
  static Future<PaintedPixels> of(WidgetTester tester, Finder finder) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find
          .descendant(
            of: finder,
            matching: find.byType(RepaintBoundary),
            matchRoot: true,
          )
          .first,
    );
    final ratio = tester.view.devicePixelRatio;
    final pixels = await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: ratio);
      final data = await image.toByteData();
      final read = PaintedPixels._(
        data!.buffer.asUint8List(),
        image.width,
        image.height,
        ratio,
      );
      image.dispose();
      return read;
    });
    return pixels!;
  }

  final Uint8List _bytes;
  final int _width;
  final int _height;
  final double _ratio;

  /// The bytes of [area], to compare it with the same area of another picture.
  Uint8List bytesIn(Rect area) {
    final bytes = BytesBuilder(copy: false);
    final (:left, :top, :right, :bottom) = _within(area);
    for (var y = top; y < bottom; y++) {
      final row = y * _width;
      bytes.add(
        Uint8List.sublistView(_bytes, (row + left) * 4, (row + right) * 4),
      );
    }
    return bytes.takeBytes();
  }

  /// The colour of the pixel that holds [place], which is on the picture.
  Color colourAt(Offset place) {
    final x = (place.dx * _ratio).floor();
    final y = (place.dy * _ratio).floor();
    RangeError.checkValueInInterval(x, 0, _width - 1, 'x');
    RangeError.checkValueInInterval(y, 0, _height - 1, 'y');
    return Color(_argbAt(x, y));
  }

  /// Every pixel in [area]: its middle and its colour.
  Iterable<({Offset at, Color color})> pixelsIn(Rect area) sync* {
    final (:left, :top, :right, :bottom) = _within(area);
    for (var y = top; y < bottom; y++) {
      for (var x = left; x < right; x++) {
        yield (
          at: Offset(x + 0.5, y + 0.5) / _ratio,
          color: Color(_argbAt(x, y)),
        );
      }
    }
  }

  /// The colours in [area], each once.
  Set<Color> coloursIn(Rect area) {
    final seen = <int>{};
    final (:left, :top, :right, :bottom) = _within(area);
    for (var y = top; y < bottom; y++) {
      for (var x = left; x < right; x++) {
        seen.add(_argbAt(x, y));
      }
    }
    return {for (final argb in seen) Color(argb)};
  }

  /// The smallest rectangle round the pixels of [area] that [matches] picks,
  /// null when it picks none.
  Rect? boundsOf(Rect area, bool Function(Color color) matches) {
    Rect? bounds;
    for (final (:at, :color) in pixelsIn(area)) {
      if (!matches(color)) continue;
      final pixel = Rect.fromCircle(center: at, radius: 0.5 / _ratio);
      bounds = bounds?.expandToInclude(pixel) ?? pixel;
    }
    return bounds;
  }

  /// How far the pixels of [area] are from [ground], on average: 0 where all
  /// have its colour, 1 for black on white.
  double inkOn(Color ground, Rect area) {
    var sum = 0.0;
    var count = 0;
    for (final pixel in pixelsIn(area)) {
      sum += colourDistance(pixel.color, ground);
      count++;
    }
    return sum / count;
  }

  ({int left, int top, int right, int bottom}) _within(Rect area) => (
    left: (area.left * _ratio).round().clamp(0, _width),
    top: (area.top * _ratio).round().clamp(0, _height),
    right: (area.right * _ratio).round().clamp(0, _width),
    bottom: (area.bottom * _ratio).round().clamp(0, _height),
  );

  int _argbAt(int x, int y) {
    final at = (y * _width + x) * 4;
    return _bytes[at + 3] << 24 |
        _bytes[at] << 16 |
        _bytes[at + 1] << 8 |
        _bytes[at + 2];
  }
}

/// The largest difference in one channel between [a] and [b], from 0 to 1.
double colourDistance(Color a, Color b) => [
  (a.a - b.a).abs(),
  (a.r - b.r).abs(),
  (a.g - b.g).abs(),
  (a.b - b.b).abs(),
].reduce((x, y) => x > y ? x : y);
