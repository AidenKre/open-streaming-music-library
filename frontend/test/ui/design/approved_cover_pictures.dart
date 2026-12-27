import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/noise.dart';

const _side = 112;

typedef _Rgb = (double, double, double);

/// The picture of album [number] of the approved pages, made as it is made for
/// them, for as long as the test runs. It has the colours before the printing,
/// while the stand-ins of `sampleCover` have those of the print. The albums are
/// numbered from 0, Salt and Signal, to 22, White Room; the pictures of the
/// artists follow.
Future<ui.Image> approvedCoverPicture(int number) async {
  final palette = _paletteOf(number);
  final rgba = Uint8List(_side * _side * 4);
  for (var y = 0; y < _side; y++) {
    for (var x = 0; x < _side; x++) {
      final (r, g, b) =
          palette[_shapeAt(
            number,
            (x + 0.5) / _side,
            (y + 0.5) / _side,
          ).clamp(0, 3)];
      final grain = 1 + (noiseAt(x, y, number + 330) - 0.5) * 0.08;
      final at = (y * _side + x) * 4;
      for (final (index, part) in [r, g, b].indexed) {
        rgba[at + index] = ((part * grain).clamp(0, 1) * 255).round();
      }
      rgba[at + 3] = 255;
    }
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
  final codec = await ui.ImageDescriptor.raw(
    buffer,
    width: _side,
    height: _side,
    pixelFormat: .rgba8888,
  ).instantiateCodec();
  final image = (await codec.getNextFrame()).image;
  addTearDown(image.dispose);
  return image;
}

double _pick(int number, int which) => noiseAt(number, which, 301);

/// Four colours, dark to light.
List<_Rgb> _paletteOf(int number) {
  final first = _pick(number, 1);
  final second = (first + 0.18 + 0.3 * _pick(number, 2)) % 1;
  final third = (first + 0.5 + 0.2 * _pick(number, 3)) % 1;
  return [
    _hsl(first, 0.45, 0.10 + 0.06 * _pick(number, 4)),
    _hsl(first, 0.55, 0.38),
    _hsl(second, 0.65, 0.58),
    _hsl(third, 0.75, 0.80),
  ];
}

_Rgb _hsl(double hue, double saturation, double light) {
  double part(int n) {
    final k = (n + hue * 12) % 12;
    final height = max(-1.0, min(min(k - 3, 9 - k), 1.0));
    return light - saturation * min(light, 1 - light) * height;
  }

  return (part(0), part(8), part(4));
}

/// Which colour of the palette album [number] has at [u], [v].
int _shapeAt(int number, double u, double v) {
  final (a, b, c) = (_pick(number, 5), _pick(number, 6), _pick(number, 7));
  final (x, y) = (u - 0.5, v - 0.5);
  return switch (number % 8) {
    0 => _sunOverSea(a, x, y, v),
    1 => (_far(x - 0.12 * (a - 0.5), y) * (7 + 5 * b)).floor() % 4,
    2 => _discOnStripes(a, x, y, u, v),
    3 => (noiseAt((u * 4).floor(), (v * 4).floor(), number + 310) * 4).floor(),
    4 =>
      ((v + 0.08 * sin(u * (9 + 6 * a) + 6 * b) + 0.05 * sin(u * 17 + c * 9)) *
                  7)
              .floor() %
          4,
    5 => _peaks(x, y, u, v),
    6 => _rays(a, x, y),
    _ => _splitWithRing(b, x, y, u, v),
  };
}

double _far(double x, double y) => sqrt(x * x + y * y);

int _sunOverSea(double a, double x, double y, double v) {
  if (_far(x, y + 0.12) < 0.2 + 0.06 * a) return 3;
  if (v > 0.58) return (v * 60).floor().isEven ? 1 : 0;
  return v > 0.45 ? 2 : (v > 0.25 ? 1 : 0);
}

int _discOnStripes(double a, double x, double y, double u, double v) {
  if (_far(x - 0.15, y + 0.1) < 0.22) return 3;
  if (((u + v) * (6 + 6 * a)).floor() % 3 == 0) return 2;
  return ((u - v) * 5).floor().isEven ? 1 : 0;
}

int _peaks(double x, double y, double u, double v) {
  double peak(double at, double steep) =>
      (1 - (u - at).abs() * steep).clamp(0, 1);
  if (v > 0.86 - 0.6 * peak(0.68, 2.6)) return 1;
  if (v > 0.78 - 0.5 * peak(0.3, 2.2)) return 0;
  return _far(x, y + 0.25) < 0.12 ? 3 : (v < 0.4 ? 2 : 1);
}

int _rays(double a, double x, double y) {
  if (_far(x, y) < 0.1) return 3;
  final count = 10 + (a * 8).floor();
  return ((atan2(y, x) + pi) / (2 * pi) * count).floor().isEven ? 2 : 0;
}

int _splitWithRing(double b, double x, double y, double u, double v) {
  if (u < 0.5 + 0.12 * (b - 0.5)) {
    final distance = _far(x + 0.25, y);
    return distance > 0.16 && distance < 0.24 ? 3 : 1;
  }
  return v > 0.4 && v < 0.52 ? 3 : ((u * 8).floor().isEven ? 0 : 2);
}
