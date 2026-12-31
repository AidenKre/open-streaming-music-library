// The listening statistics repository against the independent fixture
// workbook. Every expected value comes from workbook.json (make_workbook.py,
// written from the statistic definitions), never from the repository's SQL.
import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/history_repository.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';

import '../helpers/query_probes.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import '../helpers/test_zones.dart';
import 'catalog_seed.dart';
import 'history_snapshot_fixtures.dart';
import 'listening_stats_workbook.dart';

const _eps = 1e-6;

/// The week of 2026-01-03.
final _thisWeek = LocalWeekRange(
  DateTime.utc(2026, 1, 3),
  firstWeekday: DateTime.monday,
);

/// Rounds to the workbook's comparison precision (1 µs).
Object _close(double v) => (v * 1e6).round();

/// `YYYY-MM-DD` (day), `YYYY-MM` (month) or `YYYY` of a bucket start in the
/// zone at offset zero.
String _label(int ms, StatsBucketUnit unit) {
  final iso = DateTime.fromMillisecondsSinceEpoch(
    ms,
    isUtc: true,
  ).toIso8601String();
  return switch (unit) {
    StatsBucketUnit.year => iso.substring(0, 4),
    StatsBucketUnit.month => iso.substring(0, 7),
    StatsBucketUnit.hour || StatsBucketUnit.day => iso.substring(0, 10),
  };
}

ListeningStatsRepository _utcRepo(AppDatabase db) => ListeningStatsRepository(
  db,
  BrowseRepository(db),
  offsetAt: fixedZone(Duration.zero),
);

void _expectChart(ListeningStats s, WorkbookCase c) {
  expect(s.bucketUnit.name, c.bucketUnit, reason: c.name);
  expect(
    [for (final b in s.buckets) _label(b.startUtcMs, s.bucketUnit)],
    [for (final b in c.buckets) b.$1],
    reason: c.name,
  );
  for (var i = 0; i < s.buckets.length; i++) {
    expect(
      s.buckets[i].listeningSeconds,
      closeTo(c.buckets[i].$2, _eps),
      reason: '${c.name} ${c.buckets[i].$1}',
    );
    if (i > 0) expect(s.buckets[i].startUtcMs, s.buckets[i - 1].endUtcMs);
  }
  expect(
    s.buckets.fold<double>(0, (a, b) => a + b.listeningSeconds),
    closeTo(c.listeningSeconds, _eps),
    reason: '${c.name}: the chart holds every counted second',
  );
}

/// Ties are broken by id; a track outside the library is in no list.
void _expectTopLists(ListeningStats s, WorkbookCase c, Workbook workbook) {
  for (final (key, got) in [
    (
      'topTracks',
      [
        for (final e in s.topTracks)
          (e.entity.uuidId as Object, e.listeningSeconds, e.qualifiedPlays),
      ],
    ),
    (
      'topArtists',
      [
        for (final e in s.topArtists)
          (e.entity.id as Object, e.listeningSeconds, e.qualifiedPlays),
      ],
    ),
    (
      'topAlbums',
      [
        for (final e in s.topAlbums)
          (e.entity.id as Object, e.listeningSeconds, e.qualifiedPlays),
      ],
    ),
  ]) {
    final want = c.ranked(key);
    final reason = '${c.name} $key';
    expect(
      [for (final g in got) g.$1],
      [for (final w in want) w.$1],
      reason: reason,
    );
    for (var i = 0; i < want.length; i++) {
      expect(got[i].$2, closeTo(want[i].$2, _eps), reason: reason);
      expect(got[i].$3, want[i].$3, reason: reason);
    }
  }
  for (final e in s.topTracks) {
    expect(
      e.entity.title,
      workbook.trackTitle(e.entity.uuidId),
      reason: 'hydrated with current metadata',
    );
  }
}

typedef _Attributed = ({
  ListeningTotals totals,
  List<RankedEntry<TrackUI>> tracks,
  List<RankedEntry<ArtistUI>> artists,
  List<RankedEntry<AlbumUI>> albums,
});

void main() {
  final workbook = Workbook.load();

  group('workbook', () {
    late AppDatabase db;
    late ListeningStatsRepository repo;

    setUp(() async {
      db = testDatabase();
      await workbook.seed(db);
      repo = _utcRepo(db);
    });

    test('every case: totals, the future count, the zero-filled chart and the '
        'leading tracks, artists and albums', () async {
      for (final c in workbook.cases) {
        final boundary = c.boundary ?? workbook.maxLocalId;
        final s = await repo.load(c.range, boundary, c.capturedNowMs);
        expect(s.range, c.range);
        expect(s.capturedNowUtcMs, c.capturedNowMs);
        expect(s.boundaryLocalId, boundary);
        expect(
          s.totals.listeningSeconds,
          closeTo(c.listeningSeconds, _eps),
          reason: c.name,
        );
        expect(s.totals.qualifiedPlays, c.qualifiedPlays, reason: c.name);
        expect(s.totals.uniqueTracks, c.uniqueTracks, reason: c.name);
        expect(s.totals.activeDays, c.activeDays, reason: c.name);
        expect(s.futureTimestampCount, c.futureTimestampCount);
        _expectChart(s, c);
        _expectTopLists(s, c, workbook);
      }
    });
  });

  group('ranking precision', () {
    late AppDatabase db;
    late ListeningStatsRepository repo;
    // 2026-01-03T12:00Z.
    const now = 1767441600000;

    setUp(() async {
      db = testDatabase();
      repo = _utcRepo(db);
      final seed = CatalogSeed(db);
      await seed.artist(1, 'One');
      await seed.artist(2, 'Two');
      await seed.album(1, artistId: 1);
      await seed.album(2, artistId: 2);
      // Same recorded time (0.3 s, as micros / 1e6), split into 0.1 + 0.2
      // for t-x but one listen for t-a: a tie, so uuid ASC (and id ASC for
      // parents) decides, not a last-bit double difference.
      await seed.track('t-a', artistId: 1, albumId: 1);
      await seed.track('t-x', artistId: 2, albumId: 2);
      var id = 0;
      for (final (ref, secs) in [('t-x', 0.1), ('t-x', 0.2), ('t-a', 0.3)]) {
        await db
            .into(db.historyEvents)
            .insert(
              HistoryEventsCompanion.insert(
                eventUuid: 'p-${id++}',
                kind: 'play',
                entityType: 'track',
                entityRef: ref,
                occurredAt: now - 3600000,
                secondsPlayed: Value(secs),
                trackLength: const Value(200.0),
                pendingUpload: false,
              ),
            );
      }
    });

    test(
      'equal microsecond totals tie, whatever the summation order',
      () async {
        final s = await repo.load(_thisWeek, 1 << 40, now);
        expect([for (final e in s.topTracks) e.entity.uuidId], ['t-a', 't-x']);
        expect([for (final e in s.topArtists) e.entity.id], [1, 2]);
        expect([for (final e in s.topAlbums) e.entity.id], [1, 2]);
        for (final e in s.topTracks) {
          expect(e.listeningSeconds, closeTo(0.3, _eps));
        }
      },
    );
  });

  group('one snapshot', () {
    late AppDatabase db;
    late GatedSelects gate;
    late ListeningStatsRepository repo;
    final week = workbook.cases.firstWhere((c) => c.name == 'week');

    setUp(() async {
      gate = GatedSelects();
      db = testDatabase(interceptor: gate);
      addTearDown(gate.release);
      await workbook.seed(db);
      repo = _utcRepo(db);
    });

    // Pause load before each of its later SELECTs in turn, so a split
    // into several transactions is caught wherever the split falls.
    for (var at = 2; at <= 10; at++) {
      test('writers during load cannot mix totals, chart and lists '
          '(paused at SELECT $at)', () async {
        gate.armAt(gate.selects + at);
        final loading = repo.load(
          week.range,
          workbook.maxLocalId,
          week.capturedNowMs,
        );
        // Past load's last SELECT the gate is never reached: writers then run
        // after load, which proves nothing but must still agree.
        Future<void>? writing;
        try {
          await Future.any([gate.reached, loading]);
          // A tombstone of t-b (top track), a rewritten payload of t-c and a
          // new listen, all while load is paused.
          writing = () async {
            await db.customUpdate(
              "DELETE FROM trackmetadata WHERE uuid_id = 't-b'",
              updates: {db.trackmetadata},
              updateKind: UpdateKind.delete,
            );
            await db.customUpdate(
              'UPDATE history_events SET seconds_played = 9000 '
              "WHERE event_uuid = 'e-rewind'",
              updates: {db.historyEvents},
              updateKind: UpdateKind.update,
            );
            await db.customInsert(
              'INSERT INTO history_events (event_uuid, kind, entity_type, '
              'entity_ref, occurred_at, seconds_played, track_length, '
              "pending_upload) VALUES ('e-new', 'play', 'track', 't-e', ?, "
              '5000, 200, 1)',
              variables: [Variable.withInt(week.capturedNowMs - 60000)],
              updates: {db.historyEvents},
            );
          }();
          gate.release();
          final s = await loading;
          await writing;

          expect(
            s.totals.listeningSeconds,
            closeTo(week.listeningSeconds, _eps),
          );
          expect(
            s.buckets.fold<double>(0, (a, b) => a + b.listeningSeconds),
            closeTo(week.listeningSeconds, _eps),
          );
          final want = week.ranked('topTracks');
          expect(
            [for (final e in s.topTracks) e.entity.uuidId],
            [for (final w in want) w.$1],
          );
          for (var i = 0; i < want.length; i++) {
            expect(s.topTracks[i].listeningSeconds, closeTo(want[i].$2, _eps));
          }
          expect(
            [
              for (final e in s.topArtists)
                (e.entity.id, _close(e.listeningSeconds)),
            ],
            [for (final w in week.ranked('topArtists')) (w.$1, _close(w.$2))],
          );
          expect(
            [
              for (final e in s.topAlbums)
                (e.entity.id, _close(e.listeningSeconds)),
            ],
            [for (final w in week.ranked('topAlbums')) (w.$1, _close(w.$2))],
          );
          // The writers did run, after load.
          final after = await repo.load(
            week.range,
            workbook.maxLocalId,
            week.capturedNowMs,
          );
          expect(
            after.topTracks.map((e) => e.entity.uuidId),
            isNot(contains('t-b')),
          );
        } finally {
          // An assertion that fails after the pause must not leave the paused
          // read or the writers running into the database's close.
          gate.release();
          await loading.then<void>((_) {}, onError: (_) {});
          await writing?.then<void>((_) {}, onError: (_) {});
        }
      });
    }
  });

  group('attribution follows the current catalog', () {
    late AppDatabase db;
    late ListeningStatsRepository repo;
    final year = workbook.cases.firstWhere((c) => c.name == 'year 2025');

    setUp(() async {
      db = testDatabase();
      await workbook.seed(db);
      repo = _utcRepo(db);
    });

    Future<_Attributed> load() async {
      final boundary = workbook.maxLocalId;
      final now = year.capturedNowMs;
      return (
        totals: (await repo.load(year.range, boundary, now)).totals,
        tracks: [
          for (final e in await repo.trackRanking(
            year.range,
            boundary,
            now,
            limit: 100,
          ))
            e.entry,
        ],
        artists: [
          for (final e in await repo.artistRanking(
            year.range,
            boundary,
            now,
            limit: 100,
          ))
            e.entry,
        ],
        albums: [
          for (final e in await repo.albumRanking(
            year.range,
            boundary,
            now,
            limit: 100,
          ))
            e.entry,
        ],
      );
    }

    double secondsOf<T>(List<RankedEntry<T>> list, bool Function(T) where) =>
        list
            .where((e) => where(e.entity))
            .fold(0.0, (a, e) => a + e.listeningSeconds);

    test('a track arriving by catalog sync moves its time from unavailable '
        'into the rankings; the overall total is unchanged', () async {
      final before = await load();
      // t-never: one 35 s listen of unknown length on 2025-12-31.
      await CatalogSeed(db).track('t-never', artistId: 2, albumId: 20);
      final after = await load();
      expect(
        after.totals.listeningSeconds,
        closeTo(before.totals.listeningSeconds, _eps),
      );
      expect(after.totals.qualifiedPlays, before.totals.qualifiedPlays);
      expect(
        secondsOf(after.artists, (a) => a.id == 2),
        closeTo(secondsOf(before.artists, (a) => a.id == 2) + 35, _eps),
      );
      expect(
        secondsOf(after.albums, (a) => a.id == 20),
        closeTo(secondsOf(before.albums, (a) => a.id == 20) + 35, _eps),
      );
    });

    test('a moved track counts under its current album and artist', () async {
      final before = await load();
      final tA = before.tracks.firstWhere((e) => e.entity.uuidId == 't-a');
      // t-a moves from artist 1 / album 10 to artist 2 / album 20.
      await db.customUpdate(
        "UPDATE trackmetadata SET artist_id = 2, album_id = 20 "
        "WHERE uuid_id = 't-a'",
        updates: {db.trackmetadata},
        updateKind: UpdateKind.update,
      );
      final after = await load();
      expect(
        after.totals.listeningSeconds,
        closeTo(before.totals.listeningSeconds, _eps),
      );
      expect(
        secondsOf(after.albums, (a) => a.id == 20),
        closeTo(
          secondsOf(before.albums, (a) => a.id == 20) + tA.listeningSeconds,
          _eps,
        ),
      );
      expect(
        secondsOf(after.albums, (a) => a.id == 10),
        closeTo(
          secondsOf(before.albums, (a) => a.id == 10) - tA.listeningSeconds,
          _eps,
        ),
      );
      expect(
        secondsOf(after.artists, (a) => a.id == 1),
        closeTo(
          secondsOf(before.artists, (a) => a.id == 1) - tA.listeningSeconds,
          _eps,
        ),
      );
    });

    test('a tombstoned track leaves the rankings and joins the unavailable '
        'subtotal; never dropped, never zero', () async {
      final before = await load();
      final tC = before.tracks.firstWhere((e) => e.entity.uuidId == 't-c');
      await db.customUpdate(
        "DELETE FROM trackmetadata WHERE uuid_id = 't-c'",
        updates: {db.trackmetadata},
        updateKind: UpdateKind.delete,
      );
      await db.customUpdate(
        "DELETE FROM tracks WHERE uuid_id = 't-c'",
        updates: {db.tracks},
        updateKind: UpdateKind.delete,
      );
      final after = await load();
      expect(
        after.totals.listeningSeconds,
        closeTo(before.totals.listeningSeconds, _eps),
      );
      expect(after.totals.uniqueTracks, before.totals.uniqueTracks);
      expect(after.tracks.map((e) => e.entity.uuidId), isNot(contains('t-c')));
      expect(
        secondsOf(after.artists, (a) => a.id == 2),
        closeTo(
          secondsOf(before.artists, (a) => a.id == 2) - tC.listeningSeconds,
          _eps,
        ),
      );
    });
  });

  group('what counts as a listen', () {
    late AppDatabase db;
    late HistoryRepository history;
    late ListeningStatsRepository repo;
    late String token;

    // 2026-01-03T12:00Z; every event below is safely inside 7 days.
    const now = 1767441600000;
    const at = now - 3600000;

    setUp(() async {
      db = testDatabase();
      token = await seedTestBinding(db);
      history = HistoryRepository(db);
      repo = _utcRepo(db);
    });

    Future<ListeningTotals> totals() async =>
        (await repo.load(_thisWeek, 1 << 40, now)).totals;

    test('a pending local listen counts once; its ACK and its pulled echo '
        'add nothing', () async {
      final e = historyEvent('e1', at: at, ref: 'track-x'); // 30 s of 200 s
      await history.insertLocal(token, e);
      final before = await totals();
      expect(before.listeningSeconds, closeTo(30, _eps));
      expect(before.qualifiedPlays, 1);

      await history.applyAck(token, ['e1'], ['e1']);
      await history.applyPage(
        token,
        requestedAfter: 0,
        page: pulledPage([serverEvent(e, 1)]),
      );
      final after = await totals();
      expect(after.listeningSeconds, closeTo(30, _eps));
      expect(after.qualifiedPlays, 1);
      expect(after.uniqueTracks, 1);
    });

    test(
      'a pulled event from another device counts like a local one',
      () async {
        await history.insertLocal(
          token,
          historyEvent('local', at: at, ref: 'track-x'),
        );
        await history.applyPage(
          token,
          requestedAfter: 0,
          page: pulledPage([
            serverEvent(
              historyEvent('other-device', at: at, ref: 'track-x'),
              1,
            ),
          ]),
        );
        final t = await totals();
        expect(t.listeningSeconds, closeTo(60, _eps));
        expect(t.qualifiedPlays, 2);
        expect(t.uniqueTracks, 1);
        expect(t.activeDays, 1);
      },
    );

    test('active and finalizing drafts do not count; finalization counts '
        'once', () async {
      const uuid = '11111111-1111-4111-8111-111111111111';
      final play = historyEvent(uuid, at: at, ref: 'track-x');
      await history.checkpointDraft(
        token,
        ListenDraft(
          listenUuid: uuid,
          queueSessionId: 1,
          queueItemId: 2,
          trackUuid: 'track-x',
          startedAt: at,
          durationSeconds: 200,
          accumulatedMicros: 30000000,
          lastCheckpointAt: at + 30000,
        ),
      );
      expect((await totals()).listeningSeconds, 0, reason: 'accumulating');
      await history.freezeDraft(token, uuid, play);
      expect((await totals()).listeningSeconds, 0, reason: 'finalizing');
      await history.finalizeDraft(token, play);
      await history.finalizeDraft(token, play); // crash replay: idempotent
      final t = await totals();
      expect(t.listeningSeconds, closeTo(30, _eps));
      expect(t.qualifiedPlays, 1);
    });

    test('clicks are not listens', () async {
      await history.insertLocal(
        token,
        historyEvent('c1', kind: 'clicked', at: at, ref: 'track-x'),
      );
      final t = await totals();
      expect(t.listeningSeconds, 0);
      expect(t.qualifiedPlays, 0);
      expect(t.activeDays, 0);
    });

    test('an empty history is real zeros', () async {
      final s = await repo.load(const LocalAllTimeRange(), 0, now);
      expect(s.totals.listeningSeconds, 0);
      expect(s.totals.qualifiedPlays, 0);
      expect(s.totals.uniqueTracks, 0);
      expect(s.totals.activeDays, 0);
      expect(s.futureTimestampCount, 0);
    });
  });
}
