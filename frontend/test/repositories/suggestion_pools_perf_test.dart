// The Home suggestion pools must not walk history_events once per
// candidate track.
//
// Always run: the query plan of every pool statement reads history_events
// only in uncorrelated passes (no history_events access under a CORRELATED
// subquery), so the cost cannot grow as candidates x history.
//
// Evidence (opt-in, like stats_perf_test.dart):
//   OSML_PERF_EVIDENCE=1 [OSML_PERF_EVENTS=<n>] [OSML_PERF_LEGACY=1] \
//     flutter test --concurrency=1 --timeout 200s \
//     test/repositories/suggestion_pools_perf_test.dart
// seeds the PerfFixture (seed 20261112; its first <n> events, default
// all 100,000, over the 10,000-track catalog), prints the plans and the
// timings, and asserts the budget below on the pools load (median of 3).
// OSML_PERF_LEGACY=1 also times the statement shipped before the rewrite,
// once (keep <n> small: it is the stall).
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/recently_played_repository.dart';
import 'package:frontend/repositories/recents_snapshot_pager.dart';
import 'package:frontend/repositories/suggestion_pools_repository.dart';

import '../helpers/fake_clock.dart';
import '../helpers/server_binding.dart';
import 'catalog_seed.dart';
import 'stats_perf_fixture.dart';
import 'suggestion_pools_legacy.dart';

/// Budget for one pools load at 100,000 events (debug-mode `flutter test`,
/// in-memory database, shared machine): statistics refreshes are expected
/// under 500 ms at this size; the pools are one more Home read of the same
/// history, so they get the same order of magnitude with headroom for debug
/// mode and load (the shipped statement took minutes).
const _budgetMs = 1500;

final _env = Platform.environment;
final _evidence = _env['OSML_PERF_EVIDENCE'] == '1';

class _Recorder extends QueryInterceptor {
  final selects = <({String sql, List<Object?> args})>[];
  final elapsedMs = <int>[];
  bool on = false;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    if (!on) return super.runSelect(executor, statement, args);
    selects.add((sql: statement, args: args));
    final sw = Stopwatch()..start();
    final rows = await super.runSelect(executor, statement, args);
    elapsedMs.add(sw.elapsedMilliseconds);
    return rows;
  }
}

typedef _PlanRow = ({int id, int parent, String detail});

Future<List<_PlanRow>> _plan(
  AppDatabase db,
  String sql,
  List<Object?> args,
) async => [
  for (final r
      in await db
          .customSelect(
            'EXPLAIN QUERY PLAN $sql',
            variables: [for (final a in args) Variable(a)],
          )
          .get())
    (
      id: r.read<int>('id'),
      parent: r.read<int>('parent'),
      detail: r.read<String>('detail'),
    ),
];

/// Plan lines below a CORRELATED subquery node that read history_events
/// (by name or through one of its `idx_history_events_*` indexes, which an
/// alias does not hide) or SCAN any table (an aliased full scan would print
/// only the alias).
List<String> _correlatedHistoryReads(List<_PlanRow> plan) {
  final byId = {for (final r in plan) r.id: r};
  final found = <String>[];
  for (final r in plan) {
    if (!r.detail.contains('history_events') && !r.detail.startsWith('SCAN ')) {
      continue;
    }
    for (var p = byId[r.parent]; p != null; p = byId[p.parent]) {
      if (p.detail.contains('CORRELATED')) {
        found.add('${p.detail} > ${r.detail}');
        break;
      }
    }
  }
  return found;
}

String _render(List<_PlanRow> plan) =>
    [for (final r in plan) '${r.id}<-${r.parent} ${r.detail}'].join('\n  ');

void _poolPlanTests() {
  test('no pool statement reads history_events once per candidate '
      '(no history read under a correlated subquery)', () async {
    final recorder = _Recorder();
    final db = AppDatabase(NativeDatabase.memory().interceptWith(recorder));
    addTearDown(db.close);
    recorder.on = true;
    await SuggestionPoolsRepository(db).load(1000, perfNowMs);
    recorder.on = false;
    final pools = recorder.selects
        .where((s) => s.sql.contains('history_events'))
        .toList();
    expect(
      pools,
      hasLength(3),
      reason:
          'rediscover, recent artists, '
          'artist candidates',
    );
    for (final s in pools) {
      final plan = await _plan(db, s.sql, s.args);
      expect(
        _correlatedHistoryReads(plan),
        isEmpty,
        reason: '${s.sql}\n  ${_render(plan)}',
      );
    }
    // The check itself: the shipped statement is caught.
    final legacy = await _plan(db, legacyArtistCandidatesSql, [
      for (final v in legacyVars(1000, perfNowMs)) v.value,
    ]);
    expect(_correlatedHistoryReads(legacy), isNotEmpty);
  });
}

void _recentsPlanTests() {
  // The same guard over the other history readers on Home and
  // See all: Recently played (live and snapshot pages, first and late
  // keyset page, both chip states), the "has history" check and the See all
  // capture, page and freshness watch.
  test('no Recently played or See all statement reads history_events once '
      'per candidate (first and late page, has-history check)', () async {
    final recorder = _Recorder();
    final db = AppDatabase(NativeDatabase.memory().interceptWith(recorder));
    addTearDown(db.close);
    // A tapped artist: only then a read that asks for plays reads any.
    await seedTestBinding(db, reconciled: true);
    final seed = CatalogSeed(db);
    await seed.artist(1, 'Aria');
    await seed.click('artist', '$testInstanceId:1', at: perfNowMs - 2000);
    final recents = RecentlyPlayedRepository(db, BrowseRepository(db));
    final snapshots = HistorySnapshotService(db, clock: FakeClock());
    final pager = RecentsSnapshotPager(
      snapshots,
      recents,
      SnapshotFreshness(db),
    );
    final lateRef = RecentRef(
      type: ItemKind.track,
      ref: 't-late',
      occurredAt: perfNowMs - 1000,
      eventUuid: 'e-late',
    );
    recorder.on = true;
    for (final downloadedOnly in [false, true]) {
      await recents.page(
        boundaryLocalId: 1000,
        limit: 20,
        downloadedOnly: downloadedOnly,
        withPlays: true,
      );
      await recents.page(
        boundaryLocalId: 1000,
        after: lateRef,
        limit: 20,
        downloadedOnly: downloadedOnly,
      );
      await recents.watchRecent(downloadedOnly: downloadedOnly).first;
      final token = await pager.capture(downloadedOnly: downloadedOnly);
      await pager.page(token, null, 20);
      await pager.page(token, lateRef, 20);
      await pager.watchFreshness(token).first;
    }
    await recents.watchHasEligibleHistory().first;
    recorder.on = false;
    final reads = {
      for (final s in recorder.selects)
        if (s.sql.contains('history_events')) s.sql: s.args,
    };
    expect(
      reads.keys.where(
        (q) => q.contains(
          '(r.occurred_at, r.event_uuid, r.entity_type, r.entity_ref)',
        ),
      ),
      isNotEmpty,
      reason: 'a late keyset page is among the checked statements',
    );
    expect(
      reads.keys.where((q) => q.contains('MAX(local_id)')),
      isNotEmpty,
      reason: 'the See all capture and freshness reads are checked',
    );
    expect(
      reads.keys.where((q) => q.contains('seconds_played')),
      isNotEmpty,
      reason: "the read of the artists' plays is checked",
    );
    for (final e in reads.entries) {
      final plan = await _plan(db, e.key, e.value);
      expect(
        _correlatedHistoryReads(plan),
        isEmpty,
        reason: '${e.key}\n  ${_render(plan)}',
      );
    }
  });
}

void _timingTests() {
  test(
    'timings at the performance fixture (evidence; budget '
    '$_budgetMs ms)',
    skip: _evidence ? false : 'set OSML_PERF_EVIDENCE=1 to measure',
    () async {
      final n = int.parse(_env['OSML_PERF_EVENTS'] ?? '$perfEventCount');
      final recorder = _Recorder();
      final db = AppDatabase(NativeDatabase.memory().interceptWith(recorder));
      addTearDown(db.close);
      final sw = Stopwatch()..start();
      final fixture = PerfFixture.generate();
      await fixture.seed(db, eventLimit: n);
      final boundary = n;
      // Reason: the measurements are the evidence this test reports.
      // ignore: avoid_print
      print(
        'PERF pools fixture: $n events, ${fixture.tracks.length} tracks, '
        'seeded in ${sw.elapsedMilliseconds} ms',
      );
      final repo = SuggestionPoolsRepository(db);

      recorder
        ..selects.clear()
        ..elapsedMs.clear()
        ..on = true;
      final pools = await repo.load(boundary, perfNowMs);
      recorder.on = false;
      for (var i = 0; i < recorder.selects.length; i++) {
        final s = recorder.selects[i];
        if (!s.sql.contains('history_events')) continue;
        // Reason: the measurements are the evidence this test reports.
        // ignore: avoid_print
        print(
          'PERF pools stmt ${recorder.elapsedMs[i]} ms: '
          '${s.sql.substring(0, 80)}\n  '
          '${_render(await _plan(db, s.sql, s.args))}',
        );
      }
      final candidates = pools.artists.fold<int>(
        0,
        (a, p) => a + p.candidates.length,
      );
      // Reason: the measurements are the evidence this test reports.
      // ignore: avoid_print
      print(
        'PERF pools sizes: rediscover ${pools.rediscover.length}, '
        'artists ${pools.artists.length}, candidates $candidates',
      );

      final ms = <int>[];
      for (var i = 0; i < 3; i++) {
        final t = Stopwatch()..start();
        await repo.load(boundary, perfNowMs);
        ms.add(t.elapsedMilliseconds);
      }
      ms.sort();
      // Reason: the measurements are the evidence this test reports.
      // ignore: avoid_print
      print('PERF pools load (median of 3, ms) ${ms[1]} (runs $ms)');

      if (_env['OSML_PERF_LEGACY'] == '1') {
        final vars = [for (final v in legacyVars(boundary, perfNowMs)) v.value];
        final t = Stopwatch()..start();
        await legacyArtistPools(db, boundary, perfNowMs);
        // Reason: the measurements are the evidence this test reports.
        // ignore: avoid_print
        print(
          'PERF legacy artist pools (once, ms) ${t.elapsedMilliseconds}\n  '
          '${_render(await _plan(db, legacyArtistCandidatesSql, vars))}',
        );
      }
      // A late Recently played keyset page (print only, no budget).
      final recents = RecentlyPlayedRepository(db, BrowseRepository(db));
      final refs = await recents.eligibleRefs(
        boundaryLocalId: boundary,
        limit: 500,
      );
      if (refs.isNotEmpty) {
        final t = Stopwatch()..start();
        await recents.page(
          boundaryLocalId: boundary,
          after: refs.last,
          limit: 20,
        );
        // Reason: the measurements are the evidence this test reports.
        // ignore: avoid_print
        print(
          'PERF recents late page (after ${refs.length} refs, ms) '
          '${t.elapsedMilliseconds}',
        );
      }

      expect(ms[1], lessThan(_budgetMs));
    },
    timeout: const Timeout(Duration(seconds: 200)),
  );
}

void main() {
  _poolPlanTests();
  _recentsPlanTests();
  _timingTests();
}
