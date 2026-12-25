import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover_line.dart';

void main() {
  _fillingTests();
  _fixedTests();
}

({int count, double cover, double step}) _partsOf(CoverLine line) =>
    (count: line.count, cover: line.cover, step: line.step);

void _fillingTests() {
  test('covers that fill a line are as many as keep their least width, and no '
      'fewer or more than asked for', () {
    CoverLine line(double room, {int? most}) =>
        CoverLine.filling(room, least: 90, gap: 10, fewest: 2, most: most);

    expect(_partsOf(line(290)), (count: 3, cover: 90.0, step: 100.0));
    expect(_partsOf(line(289)), (count: 2, cover: 139.5, step: 149.5));
    expect(_partsOf(line(110)), (count: 2, cover: 50.0, step: 60.0));
    expect(_partsOf(line(590, most: 4)), (count: 4, cover: 140.0, step: 150.0));
    expect(_partsOf(line(0)), (count: 2, cover: 0.0, step: 10.0));
  });

  test('covers at their widest stand further apart', () {
    final line = CoverLine.filling(
      590,
      least: 90,
      gap: 10,
      most: 4,
      widest: 99,
    );
    expect(_partsOf(line), (count: 4, cover: 99.0, step: 150.0));
  });

  test('two cards beside each other do not overlap', () {
    for (final (inset, gap) in const [(5.0, 14.0), (7.0, 14.0), (8.0, 16.0)]) {
      final line = CoverLine.ofCards(300 + gap, inset: inset);
      expect(_partsOf(line), (count: 2, cover: 150.0, step: 150 + gap));
    }
  });
}

void _fixedTests() {
  test('covers of one width are as many as fit, one at least', () {
    for (final (room, count) in const [
      (0.0, 1),
      (219.0, 1),
      (220.0, 2),
      (339.0, 2),
      (340.0, 3),
    ]) {
      final line = CoverLine.fixed(room, cover: 100, gap: 20);
      expect(_partsOf(line), (count: count, cover: 100.0, step: 120.0));
    }
  });
}
