// How often a recent artist was played.
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/recently_played_repository.dart';

import '../helpers/query_probes.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';
import 'recents_keys.dart';

const _everyEvent = 1 << 40;

/// Aria (1) has two plays that count, one of them of a short track that is not
/// downloaded. Track m was hers when it was played and is Bram's (2) now. Cleo
/// (3) was only tapped.
Future<CatalogSeed> _seedPlays(AppDatabase db) async {
  final seed = CatalogSeed(db);
  await seedTestBinding(db, instanceId: 'srv-1', reconciled: true);
  await seed.artist(1, 'Aria');
  await seed.artist(2, 'Bram');
  await seed.artist(3, 'Cleo');
  await seed.album(1, artistId: 1, name: 'One');
  await seed.track('a', artistId: 1, albumId: 1, downloaded: true);
  await seed.track('short', artistId: 1);
  await seed.track('m', artistId: 1);
  await seed.track('b', artistId: 2, downloaded: true);
  await seed.track('c', artistId: 3, downloaded: true);

  await seed.play('a', seconds: 30);
  await seed.play('short', seconds: 20, length: 40);
  await seed.play('a', seconds: 29);
  await seed.play('a', seconds: 8 * 24 * 3600);
  await seed.play('m', seconds: 180);
  await (db.update(db.trackmetadata)..where((t) => t.uuidId.equals('m'))).write(
    const TrackmetadataCompanion(artistId: Value(2)),
  );

  await seed.click('artist', 'srv-1:3', at: 500);
  await seed.click('artist', 'srv-1:1', at: 400);
  await seed.click('track', 'a', at: 300);
  await seed.click('album', 'srv-1:1', at: 200);
  await seed.click('artist', 'srv-1:2', at: 100);
  return seed;
}

Map<String, int?> _playsOf(List<ResolvedRecent> rows) => {
  for (final row in rows) keyOf(row): row.plays,
};

void _countingTests() {
  group('the plays of an artist', () {
    for (final downloadedOnly in [false, true]) {
      test('are those the statistics count, of the tracks that are the '
          "artist's now, downloadedOnly: $downloadedOnly", () async {
        final db = testDatabase();
        await _seedPlays(db);
        final repo = RecentlyPlayedRepository(db, BrowseRepository(db));

        final page = await repo.page(
          boundaryLocalId: _everyEvent,
          limit: 10,
          downloadedOnly: downloadedOnly,
          withPlays: true,
        );

        expect(_playsOf(page), {
          'artist:3': 0,
          'artist:1': 2,
          'track:a': null,
          'album:1': null,
          'artist:2': 1,
        });
      });
    }

    test('grow in the live list with a further play', () async {
      final db = testDatabase();
      final seed = await _seedPlays(db);
      final repo = RecentlyPlayedRepository(db, BrowseRepository(db));
      final live = StreamIterator(
        repo
            .watchRecent(kind: MediaKind.artists, withPlays: true)
            .map(_playsOf),
      );
      addTearDown(live.cancel);

      await live.moveNext();
      expect(live.current, {'artist:3': 0, 'artist:1': 2, 'artist:2': 1});
      await seed.play('c', seconds: 90);
      await live.moveNext();
      expect(live.current, {'artist:3': 1, 'artist:1': 2, 'artist:2': 1});
    });
  });
}

void _statementTests() {
  test('one statement reads the plays of a whole page of artists', () async {
    final recorder = SelectRecorder(capture: true);
    final db = testDatabase(interceptor: recorder);
    await _seedPlays(db);
    final repo = RecentlyPlayedRepository(db, BrowseRepository(db));

    recorder.reset();
    final page = await repo.page(
      boundaryLocalId: _everyEvent,
      limit: 10,
      kind: MediaKind.artists,
      withPlays: true,
    );

    expect(page, hasLength(3));
    expect(recorder.countMatching(_countsPlays), 1);
  });

  test('plays are counted only for a caller that asks for them', () async {
    final recorder = SelectRecorder(capture: true);
    final db = testDatabase(interceptor: recorder);
    await _seedPlays(db);
    final repo = RecentlyPlayedRepository(db, BrowseRepository(db));
    final refs = await repo.eligibleRefs(kind: MediaKind.artists);
    recorder.reset();

    for (final read in <Future<List<ResolvedRecent>> Function(bool)>[
      (withPlays) =>
          repo.watchRecent(kind: MediaKind.artists, withPlays: withPlays).first,
      (withPlays) => repo
          .watchResolved(() => refs, withPlays: withPlays)
          .map((read) => read.rows)
          .first,
      (withPlays) => repo.page(
        boundaryLocalId: _everyEvent,
        limit: 10,
        kind: MediaKind.artists,
        withPlays: withPlays,
      ),
    ]) {
      expect(_playsOf(await read(false)), {
        'artist:3': null,
        'artist:1': null,
        'artist:2': null,
      });
      expect(recorder.countMatching(_countsPlays), 0);
      expect(_playsOf(await read(true)), {
        'artist:3': 0,
        'artist:1': 2,
        'artist:2': 1,
      });
      expect(recorder.countMatching(_countsPlays), 1);
      recorder.reset();
    }

    await repo.watchRecent().first;
    expect(recorder.countMatching(_countsPlays), 0, reason: 'as Home reads');
  });
}

bool _countsPlays(String sql) => sql.contains('seconds_played');

void main() {
  _countingTests();
  _statementTests();
}
