// The statistics and ranking pagers on the seeded statistics fixture.
// Asserted: every statistic of the shared 20,000-event / 2,000-track
// fixture equals the fixture's own oracle, the pagers traverse a whole
// ranking with no gap or repeat (also over a tie that spans a page), every
// history read searches the index (no full scan), the number of statements
// does not grow with history and the candidate index changes no result.
// EXPLAIN plans are printed as evidence only; no test asserts a wall-clock
// time. The fixtures are generated from their seed (no committed binary).
import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/listening_rank_pagers.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';

import '../helpers/fake_clock.dart';
import '../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';
import 'stats_perf_fixture.dart';

/// The shared fixture every case reads: a fifth of the full fixture's events
/// over a fifth of its tracks.
const _sharedEventCount = 20000;
const _sharedTrackCount = 2000;

void main() {
  late PerfFixture fixture;
  late AppDatabase db;
  late SelectRecorder recorder;
  late HistorySnapshotService snapshots;
  late ListeningStatsRepository stats;
  late TopTracksPager tracks;
  late TopArtistsPager artists;
  late TopAlbumsPager albums;

  setUpAll(() async {
    fixture = PerfFixture.generate(
      events: _sharedEventCount,
      tracks: _sharedTrackCount,
    );
    recorder = SelectRecorder(capture: true);
    db = testDatabase(interceptor: recorder, closeAtEnd: false);
    await fixture.seed(db);
    snapshots = HistorySnapshotService(
      db,
      clock: FakeClock(startUtcMs: perfNowMs),
    );
    stats = ListeningStatsRepository(db, BrowseRepository(db));
    tracks = TopTracksPager(snapshots, stats);
    artists = TopArtistsPager(snapshots, stats);
    albums = TopAlbumsPager(snapshots, stats);
  });

  tearDownAll(() => db.close());

  final ranges = <String, StatsRange>{
    '30 days': StatsRange.last30Days,
    'this UTC year': StatsRange.thisUtcYear,
    'all time': StatsRange.allTime,
  };

  // The windows written out by hand, not read from StatsRange.resolve: now is
  // 2026-11-12T12:00Z.
  ({int? start, int end}) windowOf(StatsRange r) => switch (r) {
    StatsRange.last30Days => (start: perfNowMs - 30 * 86400000, end: perfNowMs),
    StatsRange.thisUtcYear => (start: 1767225600000, end: 1798761600000),
    StatsRange.allTime => (start: null, end: perfNowMs),
    _ => throw ArgumentError(r),
  };

  // The oracle of the shared fixture per range, computed once.
  final oracles = <StatsRange, PerfExpect>{};
  PerfExpect oracleOf(StatsRange range) => oracles.putIfAbsent(range, () {
    final w = windowOf(range);
    return fixture.oracle(startMs: w.start, endMs: w.end);
  });

  for (final MapEntry(key: name, value: range) in ranges.entries) {
    test('$name: every statistic equals the oracle', () async {
      final want = oracleOf(range);
      final token = await snapshots.capture(range, attribution: true);
      final s = await stats.load(range, token.boundaryLocalId, perfNowMs);
      expect(
        s.totals.listeningSeconds,
        closeTo(want.listeningMicros / 1e6, 1e-3),
      );
      expect(s.totals.qualifiedPlays, want.qualifiedPlays);
      expect(s.totals.uniqueTracks, want.uniqueTracks);
      expect(s.totals.activeDays, want.activeDays);
      expect(
        s.unavailable.listeningSeconds,
        closeTo(want.unavailableMicros / 1e6, 1e-3),
      );
      expect(s.unavailable.qualifiedPlays, want.unavailableQualified);
      expect(s.futureTimestampCount, want.futureCount);
      expect(
        [for (final e in s.topTracks) (e.entity.uuidId, e.qualifiedPlays)],
        [for (final t in want.tracks.take(10)) (t.$1, t.$3)],
      );
      expect(
        [for (final e in s.topArtists) (e.entity.id, e.qualifiedPlays)],
        [for (final t in want.artists.take(10)) (t.$1, t.$3)],
      );
      expect(
        [for (final e in s.topAlbums) (e.entity.id, e.qualifiedPlays)],
        [for (final t in want.albums.take(10)) (t.$1, t.$3)],
      );
    });
  }

  Future<List<RankedPageEntry<E, K>>> traverse<E, K>(
    SnapshotPager<RankedPageEntry<E, K>, RankCursor<K>> pager,
    HistorySnapshotToken token,
  ) async {
    final all = <RankedPageEntry<E, K>>[];
    RankCursor<K>? after;
    do {
      final r = await pager.page(token, after, rankingPageSize);
      if (r is! SnapshotPage<RankedPageEntry<E, K>, RankCursor<K>>) {
        fail('expired');
      }
      all.addAll(r.items);
      // The fixture ranks at most its track count of entities. A keyset that
      // stops advancing fails here, never spins.
      if (all.length > fixture.tracks.length) {
        fail('paging did not end; stuck after ${r.nextCursor}');
      }
      after = r.nextCursor;
    } while (after != null);
    return all;
  }

  test('30 days: the three pagers traverse whole rankings equal to the '
      'oracle, with no gap and no repeat', () async {
    final want = oracleOf(StatsRange.last30Days);
    final token = await snapshots.capture(
      StatsRange.last30Days,
      attribution: true,
    );
    final t = await traverse(tracks, token);
    expect([
      for (final e in t)
        (e.cursor.key, e.cursor.listeningMicros, e.cursor.qualifiedPlays),
    ], want.tracks);
    final ar = await traverse(artists, token);
    expect([
      for (final e in ar)
        (e.cursor.key, e.cursor.listeningMicros, e.cursor.qualifiedPlays),
    ], want.artists);
    final al = await traverse(albums, token);
    expect([
      for (final e in al)
        (e.cursor.key, e.cursor.listeningMicros, e.cursor.qualifiedPlays),
    ], want.albums);
  });

  // The generated rankings hold no two neighbours with the same listening and
  // qualified plays, so a tie that spans a page is pinned on its own database:
  // 51 tracks (each with its own artist and album) with one equal qualified
  // play each, ranked by key alone.
  test('30 days: an equal tie across the first page boundary pages by key '
      'with no gap and no repeat', () async {
    String tieTrack(int i) => 'tie-${i.toString().padLeft(2, '0')}';
    final tieDb = testDatabase();
    await seedLibrary(tieDb, [
      for (var i = 1; i <= 51; i++)
        SeedTrack(
          uuid: tieTrack(i),
          title: 'Tie $i',
          artistId: i,
          artist: 'Artist $i',
          albumId: i,
          album: 'Album $i',
        ),
    ]);
    await tieDb.batch((b) {
      for (var i = 1; i <= 51; i++) {
        b.insert(
          tieDb.historyEvents,
          HistoryEventsCompanion.insert(
            eventUuid: 'tie-event-$i',
            kind: 'play',
            entityType: 'track',
            entityRef: tieTrack(i),
            occurredAt: perfNowMs - 86400000,
            secondsPlayed: const Value(60.0),
            trackLength: const Value(180.0),
            pendingUpload: false,
          ),
        );
      }
    });
    final tieSnapshots = HistorySnapshotService(
      tieDb,
      clock: FakeClock(startUtcMs: perfNowMs),
    );
    final tieStats = ListeningStatsRepository(tieDb, BrowseRepository(tieDb));
    final token = await tieSnapshots.capture(
      StatsRange.last30Days,
      attribution: true,
    );

    Future<void> expectTie<E, K>(
      SnapshotPager<RankedPageEntry<E, K>, RankCursor<K>> pager,
      List<K> keys,
    ) async {
      expect([
        for (final e in await traverse(pager, token)) e.cursor.key,
      ], keys);
      final first =
          await pager.page(token, null, rankingPageSize)
              as SnapshotPage<RankedPageEntry<E, K>, RankCursor<K>>;
      expect([for (final e in first.items) e.cursor.key], keys.take(50));
      expect(first.items.last.cursor.key, keys[49]);
      final next =
          await pager.page(token, first.nextCursor, rankingPageSize)
              as SnapshotPage<RankedPageEntry<E, K>, RankCursor<K>>;
      expect([for (final e in next.items) e.cursor.key], [keys[50]]);
      expect(next.nextCursor, isNull);
    }

    await expectTie(TopTracksPager(tieSnapshots, tieStats), [
      for (var i = 1; i <= 51; i++) tieTrack(i),
    ]);
    await expectTie(TopArtistsPager(tieSnapshots, tieStats), [
      for (var i = 1; i <= 51; i++) i,
    ]);
    await expectTie(TopAlbumsPager(tieSnapshots, tieStats), [
      for (var i = 1; i <= 51; i++) i,
    ]);
  });

  test(
    'all time: pages deep into the track ranking match the oracle',
    () async {
      final want = oracleOf(StatsRange.allTime);
      final token = await snapshots.capture(
        StatsRange.allTime,
        attribution: true,
      );
      // Jump to the middle of the ranking with the oracle's own cursor, taken
      // from the entry just before it.
      final half = want.tracks.length ~/ 2;
      final at = want.tracks[half - 1];
      final r = await tracks.page(
        token,
        RankCursor(listeningMicros: at.$2, qualifiedPlays: at.$3, key: at.$1),
        rankingPageSize,
      );
      final page =
          r
              as SnapshotPage<
                RankedPageEntry<dynamic, String>,
                RankCursor<String>
              >;
      expect(
        [for (final e in page.items) e.cursor.key],
        [for (final t in want.tracks.skip(half).take(50)) t.$1],
      );
    },
  );

  Future<List<({String sql, List<Object?> args})>> record(
    Future<void> Function() run,
  ) async {
    recorder.reset();
    await run();
    return List.of(recorder.statements);
  }

  Future<List<String>> planOf(({String sql, List<Object?> args}) s) async => [
    for (final r
        in await db
            .customSelect(
              'EXPLAIN QUERY PLAN ${s.sql}',
              variables: [for (final a in s.args) Variable(a)],
            )
            .get())
      r.read<String>('detail'),
  ];

  test('every statistics and page statement searches history_events through '
      'its index; none scans it; statement counts are fixed', () async {
    final token = await snapshots.capture(
      StatsRange.allTime,
      attribution: true,
    );
    final runs = <String, Future<void> Function()>{
      for (final MapEntry(key: name, value: range) in ranges.entries)
        'load $name': () => stats.load(range, token.boundaryLocalId, perfNowMs),
      'tracks page 1': () => tracks.page(token, null, rankingPageSize),
      'artists page 1': () => artists.page(token, null, rankingPageSize),
      'albums page 1': () => albums.page(token, null, rankingPageSize),
    };
    final counts = <String, int>{};
    for (final MapEntry(key: name, value: run) in runs.entries) {
      final statements = await record(run);
      counts[name] = statements.length;
      for (final s in statements.where(
        (s) => s.sql.contains('history_events'),
      )) {
        final plan = await planOf(s);
        // Reason: plans and statement counts are the evidence this test
        // reports.
        // ignore: avoid_print
        print('PLAN [$name] ${s.sql}\n  ${plan.join('\n  ')}');
        expect(
          plan.where((d) => d.startsWith('SCAN history_events')),
          isEmpty,
          reason: '$name: no full scan of history_events\n$plan',
        );
        expect(
          plan.any(
            (d) =>
                d.contains('history_events') &&
                d.contains('USING INDEX idx_history_events_kind_occurred'),
          ),
          isTrue,
          reason: '$name: history read through the kind index\n$plan',
        );
      }
    }
    // Reason: plans and statement counts are the evidence this test reports.
    // ignore: avoid_print
    print('PERF statements $counts');
    // load: the same statements for every range; a page: one counter check,
    // one ranking query and one hydration, whatever the history size.
    expect({for (final r in ranges.keys) counts['load $r']}, hasLength(1));
    for (final p in ['tracks', 'artists', 'albums']) {
      expect(counts['$p page 1'], 3, reason: p);
    }
  });

  // The candidate index is not in the schema; created here only
  // and dropped, it must not change what the ranking returns.
  test(
    'the spec candidate index changes no ordered 30-day track cursor',
    () async {
      final token = await snapshots.capture(
        StatsRange.last30Days,
        attribution: true,
      );
      List<(String, int, int)> cursors(
        List<RankedPageEntry<dynamic, String>> es,
      ) => [
        for (final e in es)
          (e.cursor.key, e.cursor.listeningMicros, e.cursor.qualifiedPlays),
      ];
      final before = cursors(await traverse(tracks, token));
      expect(before, isNotEmpty);
      await db.customStatement(
        'CREATE INDEX probe_spec_idx ON history_events '
        '(kind, entity_type, occurred_at, entity_ref)',
      );
      final List<(String, int, int)> after;
      try {
        after = cursors(await traverse(tracks, token));
      } finally {
        await db.customStatement('DROP INDEX probe_spec_idx');
      }
      expect(after, before);
    },
  );
}
