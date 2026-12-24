import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/seekable_length.dart';

const _length = Duration(seconds: 30);
const _inside = Duration(seconds: 10);
const _past = Duration(seconds: 31);

void main() {
  test('a position is kept between the start and the end of the track', () {
    expect(positionWithin(const Duration(seconds: -1), _length), Duration.zero);
    expect(positionWithin(_inside, _length), _inside);
    expect(positionWithin(_past, _length), _length);
  });

  test('a track of unknown or zero length has no end to stop at', () {
    for (final length in [null, Duration.zero]) {
      expect(positionWithin(_past, length), _past);
      expect(positionWithin(-_past, length), Duration.zero);
    }
  });
}
