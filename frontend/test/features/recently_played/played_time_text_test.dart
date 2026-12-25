import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_played/viewmodel/played_time_text.dart';

import '../../helpers/test_zones.dart';

void main() {
  // 20:30 on Tuesday 16 June 2026 in this zone, and Wednesday in UTC.
  final now = utcMs(2026, 6, 17, 3, 30);
  final zone = fixedZone(const Duration(hours: -7));

  for (final (name, at, text) in [
    ('an hour ago, on another day in UTC', utcMs(2026, 6, 17, 2, 5), '7:05 PM'),
    ('at the first minute of today', utcMs(2026, 6, 16, 7), '12:00 AM'),
    ('a minute before today', utcMs(2026, 6, 16, 6, 59), 'yesterday'),
    ('28 days ago, in May', utcMs(2026, 5, 19, 19), 'last month'),
  ]) {
    test('a play $name reads $text', () {
      expect(playedTimeText(at, nowUtcMs: now, offsetAt: zone), text);
    });
  }
}
