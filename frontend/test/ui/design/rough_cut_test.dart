import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/rough_cut.dart';

/// How many straight lines [outline] is made of.
int _linesOf(Path outline) {
  final metric = outline.computeMetrics().single;
  var lines = 0;
  double? direction;
  for (var at = 0.05; at < metric.length; at += 0.1) {
    final angle = metric.getTangentForOffset(at)!.angle;
    if (direction == null || (angle - direction).abs() > 1e-4) lines++;
    direction = angle;
  }
  return lines;
}

void main() {
  _toothTests();
}

void _toothTests() {
  test('a torn edge has a tooth every 6 pixels and a cut one every 10, however '
      'far each wanders', () {
    int linesWith({
      required double amplitude,
      double? tornTop,
      double? tornBottom,
    }) => _linesOf(
      cutRoughly(
        const Rect.fromLTWH(0, 0, 60, 30),
        seed: 5,
        amplitude: amplitude,
        tornTop: tornTop,
        tornBottom: tornBottom,
      ),
    );

    // Cut, the long sides have 6 teeth and the short ones 3; torn, a long one
    // has 10.
    expect(linesWith(amplitude: 1), 18);
    expect(linesWith(amplitude: 2.5), 18);
    expect(linesWith(amplitude: 1, tornTop: 1.8), 22);
    expect(linesWith(amplitude: 1, tornBottom: 1.8), 22);
    expect(linesWith(amplitude: 2.5, tornTop: 3, tornBottom: 3.6), 26);
  });
}
