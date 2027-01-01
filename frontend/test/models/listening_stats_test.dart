// Time ranges and bucket charts. Every expected instant is written out as a
// calendar date here, independently of the model's arithmetic.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/listening_stats.dart';

import '../helpers/test_zones.dart';

final _utc = fixedZone(Duration.zero);

/// 2026-01-03T12:00Z.
final _now = utcMs(2026, 1, 3, 12);

StatsWindow _window(StatsRange range, [int? now]) =>
    range.resolve(now ?? _now, offsetAt: _utc);

List<(int, int)> _bounds(List<StatsBucketSpan> spans) => [
  for (final s in spans) (s.startUtcMs, s.endUtcMs),
];

void _windowTests() {
  group('ranges resolve to half-open windows', () {
    test('a year is counted only up to now', () {
      final w = _window(LocalYearRange(2026));
      expect(w.startUtcMs, utcMs(2026, 1, 1));
      expect(w.endUtcMs, utcMs(2027, 1, 1));
      expect(w.countedEndUtcMs, _now, reason: 'future events never count');
      expect(w.unit, StatsBucketUnit.month);
    });

    test('a past year is whole; a future year counts nothing', () {
      final past = _window(LocalYearRange(2025));
      expect(past.countedEndUtcMs, utcMs(2026, 1, 1));
      final future = _window(LocalYearRange(2027));
      expect(future.startUtcMs, utcMs(2027, 1, 1));
      expect(future.countedEndUtcMs, _now);
    });

    test('all time has no start and ends at now, yearly buckets', () {
      final w = _window(const LocalAllTimeRange());
      expect(w.startUtcMs, isNull);
      expect(w.endUtcMs, _now);
      expect(w.countedEndUtcMs, _now);
      expect(w.unit, StatsBucketUnit.year);
    });

    test('a leap year resolves to its own calendar bounds', () {
      final w = _window(LocalYearRange(2024));
      expect(w.endUtcMs - w.startUtcMs!, 366 * 86400000);
    });

    test('ranges are value-equal (they key snapshot tokens)', () {
      expect(LocalYearRange(2025), LocalYearRange(2025));
      expect(LocalYearRange(2025).hashCode, LocalYearRange(2025).hashCode);
      expect(LocalYearRange(2025), isNot(LocalYearRange(2026)));
      expect(LocalYearRange(2025), isNot(LocalMonthRange(2025, 1)));
      expect(const LocalAllTimeRange(), const LocalAllTimeRange());
    });
  });
}

void _bucketTests() {
  group('bucket spans', () {
    test('all time with no listen has none', () {
      expect(_window(const LocalAllTimeRange()).bucketSpans(), isEmpty);
    });

    test('now at exactly 1 January: the last bucket of all time is the year '
        'before', () {
      final spans = _window(
        const LocalAllTimeRange(),
        utcMs(2026, 1, 1),
      ).bucketSpans(earliestListenUtcMs: utcMs(2025, 12, 31, 23, 59));
      expect(_bounds(spans), [(utcMs(2025, 1, 1), utcMs(2026, 1, 1))]);
    });

    test('are unmodifiable', () {
      final spans = _window(LocalMonthRange(2026, 1)).bucketSpans();
      expect(
        () => spans.add(const StatsBucketSpan(0, 1)),
        throwsUnsupportedError,
      );
    });
  });
}

void main() {
  _windowTests();
  _bucketTests();
}
