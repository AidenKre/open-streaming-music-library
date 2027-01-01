// The rankings of the statistics and the order Recently played add up the plays
// of each track before they look anything up in the library.

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/listening_stats_repository.dart';

import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';

late AppDatabase _db;
late SelectRecorder _recorder;

void main() {
  setUp(() {
    _recorder = SelectRecorder(capture: true);
    _db = testDatabase(interceptor: _recorder);
  });

  _rankingTests();
  _recentlyPlayedTests();
}

/// Artist 2 has 'one' and 'two', artist 1 has 'three'. Album 11 is 'one' alone,
/// album 12 has a track of each artist.
Future<void> _seedLibrary() async {
  final seed = CatalogSeed(_db);
  await seed.artist(1, 'Zoe');
  await seed.artist(2, 'Ann');
  await seed.album(11, artistId: 2, name: 'Alone');
  await seed.album(12, artistId: 1, name: 'Shared');
  await seed.track('one', artistId: 2, albumId: 11);
  await seed.track('two', artistId: 2, albumId: 12);
  await seed.track('three', artistId: 1, albumId: 12);
}

/// [count] listens of [track], each of [seconds] of its 200.
Future<void> _seedPlays(String track, int count, double seconds) =>
    _db.batch((batch) {
      for (var i = 0; i < count; i++) {
        batch.insert(
          _db.historyEvents,
          HistoryEventsCompanion.insert(
            eventUuid: '$track-$i',
            kind: 'play',
            entityType: 'track',
            entityRef: track,
            occurredAt: 1000 + i,
            secondsPlayed: Value(seconds),
            trackLength: const Value(200),
            pendingUpload: false,
          ),
        );
      }
    });

void _rankingTests() {
  test('2,000 plays are added up by track, and the artist or album of each '
      'track is looked up after that', () async {
    await _seedLibrary();
    // Under 30 of 200 seconds a listen counts as time and not as a play.
    await _seedPlays('one', 700, 40);
    await _seedPlays('two', 500, 20);
    await _seedPlays('three', 800, 47.5);
    // No track of the library.
    await _seedPlays('gone', 1, 90000);
    _recorder.reset();

    final stats = await ListeningStatsRepository(
      _db,
      BrowseRepository(_db),
    ).load(const LocalAllTimeRange(), 1 << 40, 100000);

    expect(
      [
        for (final e in stats.topTracks)
          (e.entity.uuidId, e.listeningSeconds, e.qualifiedPlays),
      ],
      [('three', 38000.0, 800), ('one', 28000.0, 700), ('two', 10000.0, 0)],
    );
    // As much time for both, so the plays decide.
    expect(
      [
        for (final e in stats.topArtists)
          (e.entity.id, e.listeningSeconds, e.qualifiedPlays),
      ],
      [(1, 38000.0, 800), (2, 38000.0, 700)],
    );
    expect(
      [
        for (final e in stats.topAlbums)
          (e.entity.id, e.listeningSeconds, e.qualifiedPlays),
      ],
      [(12, 48000.0, 800), (11, 28000.0, 700)],
    );

    final rankings = [
      for (final statement in [..._recorder.statements])
        if (statement.sql.contains('AS micros')) statement,
    ];
    expect(rankings, hasLength(3));
    for (final ranking in rankings) {
      final steps = await _db.planOf(ranking);
      final lookup = steps.singleWhere(
        (step) => step.detail.startsWith('CORRELATED'),
        orElse: () => fail('no single lookup:\n${steps.join('\n')}'),
      );
      _expectInside(steps, lookup.within);
    }
  });
}

void _recentlyPlayedTests() {
  test('a list by Recently played takes the last play of each track before it '
      'looks up the track, newest first', () async {
    final seed = CatalogSeed(_db);
    for (final (id, last, early) in [(3, 10, 5), (1, 20, 4), (2, 30, 3)]) {
      await seed.artist(id, 'Artist $id');
      await seed.album(id, artistId: id, name: 'Album $id');
      await seed.track('last-$id', artistId: id, albumId: id);
      await seed.track('early-$id', artistId: id, albumId: id);
      await seed.play('last-$id', seconds: 60, at: last);
      await seed.play('last-$id', seconds: 60, at: 2);
      await seed.play('early-$id', seconds: 60, at: early);
    }
    // A tap is no listen.
    await seed.click('track', 'last-3', at: 99);
    final repo = BrowseRepository(_db);
    ListQuery byPlayed(MediaKind kind) =>
        ListQuery(kind: kind, sort: LibrarySort.recentlyPlayed);

    _recorder.reset();
    final albums = await repo.watchAlbumRows(byPlayed(.albums)).first;
    final artists = await repo.watchArtistRows(byPlayed(.artists)).first;
    final tracks = await repo.watchTrackRows(byPlayed(.tracks)).first;

    expect([for (final row in albums) row.id], [2, 1, 3]);
    expect([for (final row in artists) row.id], [2, 1, 3]);
    expect(
      [for (final row in tracks) row.uuidId],
      ['last-2', 'last-1', 'last-3', 'early-3', 'early-1', 'early-2'],
    );

    final lists = [
      for (final statement in [..._recorder.statements])
        if (statement.sql.contains('last_played_at')) statement,
    ];
    expect(lists, hasLength(3));
    for (final list in lists) {
      final steps = await _db.planOf(list);
      final lookup = steps.singleWhere(
        (step) =>
            step.detail.startsWith('SEARCH tm ') &&
            step.within.any((outer) => outer.endsWith('played')),
        orElse: () => fail('no single search:\n${steps.join('\n')}'),
      );
      _expectInside(steps, lookup.within);
    }
  });
}

/// Expects that the history is read in a subquery of the step that is part of
/// [outer], and not beside it.
void _expectInside(List<PlanStep> steps, List<String> outer) {
  final history = steps.singleWhere(
    (step) => step.detail.contains('idx_history_events_kind_occurred'),
  );
  final plan = steps.join('\n');
  expect(history.within.take(outer.length), outer, reason: plan);
  expect(history.within.length, greaterThan(outer.length), reason: plan);
}
