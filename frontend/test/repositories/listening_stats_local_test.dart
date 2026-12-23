// Statistics of the local-calendar ranges. Listens are placed at written-out
// UTC instants and every expectation is counted by hand.
import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';

import '../helpers/test_database.dart';
import '../helpers/test_zones.dart';
import 'catalog_seed.dart';

final _now = utcMs(2027, 3, 1);
const _boundary = 1 << 40;

var _seq = 0;

Future<void> _listen(
  AppDatabase db,
  int at,
  double seconds, {
  String track = 't-1',
  bool pending = false,
}) => db
    .into(db.historyEvents)
    .insert(
      HistoryEventsCompanion.insert(
        eventUuid: 'local-${_seq++}',
        kind: 'play',
        entityType: 'track',
        entityRef: track,
        occurredAt: at,
        secondsPlayed: Value(seconds),
        trackLength: const Value(200.0),
        pendingUpload: pending,
      ),
    );

ListeningStatsRepository _repo(AppDatabase db, ZoneOffsetAt offsetAt) =>
    ListeningStatsRepository(db, BrowseRepository(db), offsetAt: offsetAt);

Future<ListeningStats> _load(ListeningStatsRepository repo, StatsRange range) =>
    repo.load(range, _boundary, _now);

/// The seconds of every non-empty bucket, by bucket index.
Map<int, double> _filled(ListeningStats s) => {
  for (var i = 0; i < s.buckets.length; i++)
    if (s.buckets[i].listeningSeconds != 0) i: s.buckets[i].listeningSeconds,
};

LocalDayRange _day(int year, int month, int day) =>
    LocalDayRange(DateTime.utc(year, month, day));

LocalWeekRange _week(int day) =>
    LocalWeekRange(DateTime.utc(2026, 6, day), firstWeekday: DateTime.monday);

void _twoZoneTests() {
  group('local days in two zones', () {
    test('a listen at 23:30 and one at 00:30 local land on two days', () async {
      final db = testDatabase();
      // UTC+10: 16 Jun 23:30 and 17 Jun 00:30.
      await _listen(db, utcMs(2026, 6, 16, 13, 30), 31);
      await _listen(db, utcMs(2026, 6, 16, 14, 30), 47);
      // UTC-7: 23 Jun 23:30 and 24 Jun 00:30.
      await _listen(db, utcMs(2026, 6, 24, 6, 30), 53);
      await _listen(db, utcMs(2026, 6, 24, 7, 30), 61);
      var offset = const Duration(hours: 10);
      final repo = _repo(db, (_) => offset);

      Future<void> twoDays(int first, double a, double b, int week) async {
        final one = await _load(repo, _day(2026, 6, first));
        expect(one.totals.listeningSeconds, a);
        expect(_filled(one), {23: a});
        final two = await _load(repo, _day(2026, 6, first + 1));
        expect(two.totals.listeningSeconds, b);
        expect(_filled(two), {0: b});
        final both = await _load(repo, _week(week));
        expect(both.totals.activeDays, 2);
        expect(_filled(both), {first - week: a, first - week + 1: b});
      }

      await twoDays(16, 31, 47, 15);
      offset = const Duration(hours: -7);
      await twoDays(23, 53, 61, 22);

      // The same stored listens, viewed again from UTC: one day.
      offset = Duration.zero;
      final utc = await _load(repo, _week(15));
      expect(utc.totals.activeDays, 1);
      expect(_filled(utc), {1: 78.0});
    });

    test('the pending count, the top lists and the ranking pages use the same '
        'local day', () async {
      final db = testDatabase();
      final seed = CatalogSeed(db);
      await seed.artist(1, 'One');
      await seed.album(1, artistId: 1);
      await seed.track('t-1', artistId: 1, albumId: 1);
      await seed.track('t-2', artistId: 1, albumId: 1);
      // UTC+10: 16 Jun 23:30, then 17 Jun 00:30.
      await _listen(db, utcMs(2026, 6, 16, 13, 30), 31, pending: true);
      await _listen(
        db,
        utcMs(2026, 6, 16, 14, 30),
        90,
        track: 't-2',
        pending: true,
      );
      final repo = _repo(db, fixedZone(const Duration(hours: 10)));
      final range = _day(2026, 6, 16);

      expect(await repo.pendingListens(range, _boundary, _now), 1);
      final s = await _load(repo, range);
      expect([for (final e in s.topTracks) e.entity.uuidId], ['t-1']);
      expect(s.topArtists.single.listeningSeconds, 31);
      expect(s.topAlbums.single.listeningSeconds, 31);
      final tracks = await repo.trackRanking(range, _boundary, _now, limit: 10);
      expect([for (final e in tracks) e.entry.entity.uuidId], ['t-1']);
      final artists = await repo.artistRanking(
        range,
        _boundary,
        _now,
        limit: 10,
      );
      expect(artists.single.entry.listeningSeconds, 31);
      final albums = await repo.albumRanking(range, _boundary, _now, limit: 10);
      expect(albums.single.entry.listeningSeconds, 31);
    });
  });
}

void _daylightSavingTests() {
  group('local days across daylight saving', () {
    test('the 23-hour day takes its own listens only', () async {
      final db = testDatabase();
      await _listen(db, utcMs(2026, 3, 8, 8, 30), 31); // 8 Mar 00:30
      await _listen(db, utcMs(2026, 3, 9, 6, 30), 47); // 8 Mar 23:30
      await _listen(db, utcMs(2026, 3, 9, 7, 30), 53); // 9 Mar 00:30
      final repo = _repo(db, pacificZone);

      final day = await _load(repo, _day(2026, 3, 8));
      expect(day.buckets, hasLength(23));
      expect(_filled(day), {0: 31.0, 22: 47.0});
      expect(day.totals.listeningSeconds, 78);
      final month = await _load(repo, LocalMonthRange(2026, 3));
      expect(month.buckets, hasLength(31));
      expect(_filled(month), {7: 78.0, 8: 53.0});
      expect(month.totals.activeDays, 2);
    });

    test('the 25-hour day keeps both 1 AM hours', () async {
      final db = testDatabase();
      await _listen(db, utcMs(2026, 11, 1, 8, 30), 31); // 1:30 daylight
      await _listen(db, utcMs(2026, 11, 1, 9, 30), 47); // 1:30 standard
      await _listen(db, utcMs(2026, 11, 2, 7, 30), 53); // 1 Nov 23:30
      await _listen(db, utcMs(2026, 11, 2, 8, 30), 61); // 2 Nov 00:30
      final repo = _repo(db, pacificZone);

      final day = await _load(repo, _day(2026, 11, 1));
      expect(day.buckets, hasLength(25));
      expect(_filled(day), {1: 31.0, 2: 47.0, 24: 53.0});
      expect(day.totals.listeningSeconds, 131);
      final month = await _load(repo, LocalMonthRange(2026, 11));
      expect(_filled(month), {0: 131.0, 1: 61.0});
      expect(month.totals.activeDays, 2);
    });
  });
}

void _longRangeTests() {
  group('local years and all time', () {
    test('months, years and active days follow the local calendar', () async {
      final db = testDatabase();
      // Pacific: 31 Dec 2026 10:00 and 23:30 (on two UTC days), 1 Jan 2027.
      await _listen(db, utcMs(2026, 12, 31, 18), 31);
      await _listen(db, utcMs(2027, 1, 1, 7, 30), 47);
      await _listen(db, utcMs(2027, 1, 1, 8, 30), 53);
      final repo = _repo(db, pacificZone);

      final year = await _load(repo, LocalYearRange(2026));
      expect(year.buckets, hasLength(12));
      expect(_filled(year), {11: 78.0});
      expect(year.totals.activeDays, 1);

      final all = await _load(repo, const LocalAllTimeRange());
      expect(all.bucketUnit, StatsBucketUnit.year);
      expect(all.chartCapped, isFalse);
      expect([for (final b in all.buckets) b.listeningSeconds], [78.0, 53.0]);
      expect(all.buckets.first.startUtcMs, utcMs(2026, 1, 1, 8));
      expect(all.totals.listeningSeconds, 131);
      expect(all.totals.activeDays, 2);
    });
  });
}

void _storedDataTests() {
  group('local ranges and stored data', () {
    test('reading local ranges changes nothing stored, and the UTC ranges '
        'keep their UTC buckets', () async {
      final db = testDatabase();
      await _listen(db, utcMs(2026, 6, 16, 13, 30), 31, pending: true);
      await _listen(db, utcMs(2026, 6, 16, 14, 30), 47);
      Future<Object> stored() async {
        final rows = await db
            .customSelect('SELECT * FROM history_events ORDER BY local_id')
            .get();
        final schema = await db
            .customSelect("SELECT sql FROM sqlite_master ORDER BY name")
            .get();
        final changes = await db
            .customSelect('SELECT total_changes() AS n')
            .getSingle();
        return [
          [for (final r in rows) r.data],
          [for (final r in schema) r.data],
          changes.data,
        ];
      }

      final before = await stored();
      final repo = _repo(db, fixedZone(const Duration(hours: 10)));
      for (final range in [
        _day(2026, 6, 16),
        _week(16),
        LocalMonthRange(2026, 6),
        LocalYearRange(2026),
        const LocalAllTimeRange(),
      ]) {
        await _load(repo, range);
        await repo.pendingListens(range, _boundary, _now);
      }
      final utcYear = await _load(repo, StatsRange.year(2026));

      expect(await stored(), before);
      expect(utcYear.buckets.first.startUtcMs, utcMs(2026, 1, 1));
      expect(utcYear.totals.activeDays, 1);
    });
  });
}

void main() {
  _twoZoneTests();
  _daylightSavingTests();
  _longRangeTests();
  _storedDataTests();
}
