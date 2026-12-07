import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/json_fields.dart';

void main() {
  group('jsonCountOrNull', () {
    test('reads an int of at least 0', () {
      expect(jsonCountOrNull({'n': 0}, 'n'), 0);
      expect(jsonCountOrNull({'n': 7}, 'n'), 7);
    });

    test('anything else is unknown, never 0', () {
      for (final bad in <Object?>[-1, '7', 7.0, 1.5, true, null, <int>[]]) {
        expect(jsonCountOrNull({'n': bad}, 'n'), isNull, reason: '$bad');
      }
      expect(jsonCountOrNull(<String, Object?>{}, 'n'), isNull);
    });
  });
}
