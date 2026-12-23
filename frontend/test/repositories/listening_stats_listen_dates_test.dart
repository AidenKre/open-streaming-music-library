// When the first listen was, and which days, months and years have listens.
// Listens are placed at written-out UTC instants; every date expected is
// counted by hand in the zone the test names.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';

import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';
import '../helpers/test_zones.dart';
import 'catalog_seed.dart';

final _now = utcMs(2027, 3, 1);
const _boundary = 1 << 40;

final ZoneOffsetAt _east = fixedZone(const Duration(hours: 10));
final ZoneOffsetAt _west = fixedZone(const Duration(hours: -7));

ListeningStatsRepository _repo(AppDatabase db, ZoneOffsetAt offsetAt) =>
    ListeningStatsRepository(db, BrowseRepository(db), offsetAt: offsetAt);

LocalDayRange _day(int month, int day) =>
    LocalDayRange(DateTime.utc(2026, month, day));

void _firstListenTests() {
  group('the first listen', () {
    test('is the earliest one that counts, by local day east and west of '
        'UTC', () async {
      final db = testDatabase();
      final seed = CatalogSeed(db);
      // Later ones first, so the order of the rows says nothing.
      await seed.listen(utcMs(2026, 6, 17, 7), 31);
      await seed.listen(utcMs(2026, 6, 16, 14), 31);
      await seed.listen(utcMs(2026, 6, 16, 13, 59), 31);
      // Neither a click nor a listen of no length counts.
      await seed.click('track', 't-1', at: utcMs(2026, 6, 1));
      await seed.listen(utcMs(2026, 6, 2), 0);

      Future<int?> first(ZoneOffsetAt zone, StatsRange range) async =>
          (await _repo(
            db,
            zone,
          ).load(range, _boundary, _now)).totals.firstListenUtcMs;

      const all = LocalAllTimeRange();
      expect(await first(_east, all), utcMs(2026, 6, 16, 13, 59));
      expect(await first(_west, all), utcMs(2026, 6, 16, 13, 59));
      // 17 June starts at 14:00 UTC of the 16th in the east, and at 07:00 UTC
      // of the 17th in the west.
      expect(await first(_east, _day(6, 17)), utcMs(2026, 6, 16, 14));
      expect(await first(_west, _day(6, 17)), utcMs(2026, 6, 17, 7));
    });

    test('is null without a listen that counts', () async {
      final db = testDatabase();
      final repo = _repo(db, _east);
      Future<int?> first(StatsRange range, int boundary) async =>
          (await repo.load(range, boundary, _now)).totals.firstListenUtcMs;

      expect(await first(const LocalAllTimeRange(), _boundary), isNull);
      final seed = CatalogSeed(db);
      await seed.listen(_now, 31);
      expect(await first(const LocalAllTimeRange(), _boundary), isNull);
      await seed.listen(utcMs(2026, 6, 16), 31);
      expect(await first(_day(6, 20), _boundary), isNull);
      expect(await first(const LocalAllTimeRange(), 1), isNull);
    });
  });
}

/// The dates of the buckets of [range]'s chart that are not zero, by the full
/// read.
Future<Set<DateTime>> _filledBuckets(
  ListeningStatsRepository repo,
  StatsRange range,
  ZoneOffsetAt zone,
) async {
  final stats = await repo.load(range, _boundary, _now);
  return {
    for (final bucket in stats.buckets)
      if (bucket.listeningSeconds != 0)
        localDateOf(bucket.startUtcMs, offsetAt: zone),
  };
}

void _dateTests() {
  group('the dates with listens', () {
    test('are the days, months and years of the zone, on both sides of each '
        'daylight-saving change', () async {
      final db = testDatabase();
      final seed = CatalogSeed(db);
      // Pacific time, each a half hour before or after a midnight.
      await seed.listen(utcMs(2026, 3, 1, 7, 30), 31); // 28 Feb 23:30
      await seed.listen(utcMs(2026, 3, 8, 8, 30), 31); // 8 Mar 00:30
      await seed.listen(utcMs(2026, 3, 9, 6, 30), 31); // 8 Mar 23:30
      await seed.listen(utcMs(2026, 3, 10, 7, 30), 31); // 10 Mar 00:30
      await seed.listen(utcMs(2026, 11, 2, 7, 30), 31); // 1 Nov 23:30
      await seed.listen(utcMs(2026, 11, 3, 8, 30), 31); // 3 Nov 00:30
      await seed.listen(utcMs(2027, 1, 1, 7, 30), 31); // 31 Dec 23:30
      await seed.listen(utcMs(2027, 1, 1, 8, 30), 31); // 1 Jan 00:30
      final repo = _repo(db, pacificZone);

      final expected = <StatsRange, Set<DateTime>>{
        LocalMonthRange(2026, 2): {DateTime.utc(2026, 2, 28)},
        LocalMonthRange(2026, 3): {
          DateTime.utc(2026, 3, 8),
          DateTime.utc(2026, 3, 10),
        },
        LocalMonthRange(2026, 11): {
          DateTime.utc(2026, 11, 1),
          DateTime.utc(2026, 11, 3),
        },
        LocalMonthRange(2026, 12): {DateTime.utc(2026, 12, 31)},
        LocalMonthRange(2026, 6): {},
        LocalWeekRange(DateTime.utc(2026, 3, 8), firstWeekday: DateTime.monday):
            {DateTime.utc(2026, 3, 8)},
        LocalYearRange(2026): {
          DateTime.utc(2026, 2),
          DateTime.utc(2026, 3),
          DateTime.utc(2026, 11),
          DateTime.utc(2026, 12),
        },
        const LocalAllTimeRange(): {DateTime.utc(2026), DateTime.utc(2027)},
        _day(3, 8): {DateTime.utc(2026, 3, 8)},
      };
      for (final MapEntry(key: range, value: dates) in expected.entries) {
        final reason = '$range from $dates';
        expect(
          await repo.datesWithListens(range, _boundary, _now),
          dates,
          reason: reason,
        );
        expect(
          await _filledBuckets(repo, range, pacificZone),
          dates,
          reason: 'full read, $reason',
        );
      }
    });

    test('follow the zone they are viewed from', () async {
      final db = testDatabase();
      await CatalogSeed(db).listen(utcMs(2026, 6, 30, 20), 31);

      Future<Set<DateTime>> months(ZoneOffsetAt zone, StatsRange year) =>
          _repo(db, zone).datesWithListens(year, _boundary, _now);

      expect(await months(_east, LocalYearRange(2026)), {
        DateTime.utc(2026, 7),
      });
      expect(await months(_west, LocalYearRange(2026)), {
        DateTime.utc(2026, 6),
      });
      // A UTC year has UTC months, whatever the zone.
      expect(await months(_west, StatsRange.year(2026)), {
        DateTime.utc(2026, 6),
      });
    });
  });
}

void _countedTests() {
  group('the read of the dates with listens', () {
    test('leaves out what the numbers leave out', () async {
      final db = testDatabase();
      final repo = _repo(db, _east);
      final seed = CatalogSeed(db);
      final june = LocalMonthRange(2026, 6);
      // The range's own end is later than this now: 20 June, 10:00 in the east.
      final now = utcMs(2026, 6, 20);

      expect(await repo.datesWithListens(june, _boundary, now), isEmpty);
      expect(
        await repo.datesWithListens(const LocalAllTimeRange(), _boundary, now),
        isEmpty,
      );

      await seed.listen(utcMs(2026, 6, 5), 31);
      await seed.click('track', 't-1', at: utcMs(2026, 6, 6));
      await seed.listen(utcMs(2026, 6, 7), 0);
      await seed.listen(utcMs(2026, 6, 25), 31);
      await seed.listen(utcMs(2026, 6, 8), maxListenSeconds + 1);
      await seed.listen(utcMs(2026, 6, 9), 31);

      // The sixth row was written after the boundary was taken.
      expect(await repo.datesWithListens(june, 5, now), {
        DateTime.utc(2026, 6, 5),
      });
      expect(await repo.datesWithListens(june, 6, now), {
        DateTime.utc(2026, 6, 5),
        DateTime.utc(2026, 6, 9),
      });
    });

    test(
      'is one statement over the history alone, without a ranking',
      () async {
        final recorder = SelectRecorder(capture: true);
        final db = testDatabase(interceptor: recorder);
        await CatalogSeed(db).listen(utcMs(2026, 6, 5), 31);
        final repo = _repo(db, _east);

        for (final range in [
          LocalMonthRange(2026, 6),
          LocalYearRange(2026),
          const LocalAllTimeRange(),
        ]) {
          recorder.reset();
          await repo.datesWithListens(range, _boundary, _now);
          expect(recorder.selects, 1);
          expect(
            recorder.countMatching(
              (sql) => sql.contains('tracks') || sql.contains('LIMIT'),
            ),
            0,
          );
        }
      },
    );
  });
}

void main() {
  _firstListenTests();
  _dateTests();
  _countedTests();
}
