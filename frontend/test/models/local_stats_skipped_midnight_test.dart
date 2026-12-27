// Local days where a zone skips midnight. Expected instants are written out as
// UTC dates and hours, independently of the model's arithmetic.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/listening_stats.dart';

import '../helpers/test_zones.dart';

/// Cuba: UTC-5, then from 05:00 UTC on 8 March 2026 UTC-4, when local midnight
/// is skipped (the clock goes from 00:00 straight to 01:00), until 05:00 UTC
/// on 1 November 2026.
Duration cubaZone(int instant) {
  final daylight =
      instant >= utcMs(2026, 3, 8, 5) && instant < utcMs(2026, 11, 1, 5);
  return Duration(hours: daylight ? -4 : -5);
}

final _now = utcMs(2026, 12, 1);

void _skippedMidnightTests() {
  group('skipped local midnight', () {
    test('the day starts at 05:00 UTC, the first instant of that date', () {
      final w = LocalDayRange(
        DateTime.utc(2026, 3, 8),
      ).resolve(_now, offsetAt: cubaZone);
      expect(w.startUtcMs, utcMs(2026, 3, 8, 5));
    });

    test('the skipped-midnight day has 23 hour buckets and the day before '
        'keeps its last hour', () {
      final day = LocalDayRange(
        DateTime.utc(2026, 3, 8),
      ).resolve(_now, offsetAt: cubaZone).bucketPlan();
      expect(day.spans.length, 23);
      expect(day.spans.first.startUtcMs, utcMs(2026, 3, 8, 5));

      final before = LocalDayRange(
        DateTime.utc(2026, 3, 7),
      ).resolve(_now, offsetAt: cubaZone).bucketPlan();
      expect(before.spans.length, 24);
      expect(before.spans.last.startUtcMs, utcMs(2026, 3, 8, 4));
      expect(before.spans.last.endUtcMs, utcMs(2026, 3, 8, 5));
    });

    test('a week starting on the skipped-midnight date has 7 day buckets', () {
      final plan = LocalWeekRange(
        DateTime.utc(2026, 3, 8),
        firstWeekday: DateTime.sunday,
      ).resolve(_now, offsetAt: cubaZone).bucketPlan();
      expect(plan.spans.length, 7);
      expect(plan.spans.first.startUtcMs, utcMs(2026, 3, 8, 5));
      expect(
        plan.spans.first.endUtcMs - plan.spans.first.startUtcMs,
        23 * 3600000,
      );
    });
  });
}

void main() {
  _skippedMidnightTests();
}
