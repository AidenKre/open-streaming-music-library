import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/percent_text.dart';

void main() {
  test('a part is given in the nearest whole percent, and as 100% only when '
      'all is done', () {
    for (final (part, text) in [
      (0.0, '0%'),
      (0.29, '29%'),
      (0.456, '46%'),
      (0.99, '99%'),
      (0.996, '99%'),
      (0.99999, '99%'),
      (1.0, '100%'),
    ]) {
      expect(percentText(part), text, reason: '$part');
    }
  });
}
