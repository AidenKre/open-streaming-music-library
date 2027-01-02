// A snapshot of the recents of one kind, and the plays it holds.
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/history_snapshot.dart';
import 'package:frontend/repositories/recently_played_repository.dart';
import 'package:frontend/repositories/recents_snapshot_pager.dart';

import '../helpers/fake_clock.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';
import 'recents_keys.dart';

/// Two artists, each with an album track (a, b) and a single (s, u); every
/// artist, album, single and album track is tapped, one more album as well.
Future<(AppDatabase, CatalogSeed, RecentsSnapshotPager)> _setUp() async {
  final db = testDatabase();
  final seed = CatalogSeed(db);
  await seedTestBinding(db, instanceId: 'srv-1', reconciled: true);
  await seed.artist(1, 'Aria');
  await seed.artist(2, 'Bram');
  await seed.album(1, artistId: 1, name: 'One');
  await seed.album(2, artistId: 2, name: 'Two');
  await seed.album(3, artistId: 1, single: true);
  await seed.album(4, artistId: 2, single: true);
  await seed.track('a', artistId: 1, albumId: 1);
  await seed.track('b', artistId: 2, albumId: 2);
  await seed.track('s', artistId: 1, albumId: 3);
  await seed.track('u', artistId: 2, albumId: 4);
  await seed.play('b', seconds: 60);
  for (final (i, (type, ref)) in [
    ('artist', 'srv-1:1'),
    ('track', 's'),
    ('album', 'srv-1:2'),
    ('track', 'a'),
    ('artist', 'srv-1:2'),
    ('album', 'srv-1:1'),
    ('track', 'u'),
  ].indexed) {
    await seed.click(type, ref, at: 100 + i);
  }
  final pager = RecentsSnapshotPager(
    HistorySnapshotService(db, clock: FakeClock()),
    RecentlyPlayedRepository(db, BrowseRepository(db)),
    SnapshotFreshness(db),
  );
  return (db, seed, pager);
}

Future<SnapshotPage<ResolvedRecent, RecentRef>> _page(
  RecentsSnapshotPager pager,
  HistorySnapshotToken token, {
  RecentRef? after,
  int limit = 10,
  bool withPlays = false,
}) async =>
    switch (await pager.page(token, after, limit, withPlays: withPlays)) {
      final SnapshotPage<ResolvedRecent, RecentRef> page => page,
      SnapshotExpired() => fail('expected a page'),
    };

void _tokenTests() {
  test('the tokens of different kinds differ, and each lists its own kind '
      'only', () async {
    final (_, _, pager) = await _setUp();
    final tokens = [
      await pager.capture(downloadedOnly: false),
      for (final kind in MediaKind.values)
        await pager.capture(downloadedOnly: false, kind: kind),
    ];

    expect(tokens.toSet(), hasLength(5));
    expect(
      [
        for (final token in tokens.skip(1))
          (await _page(pager, token)).items.map(keyOf).toList(),
      ],
      [
        ['artist:2', 'artist:1'],
        ['album:1', 'album:2'],
        ['track:u', 'track:s'],
        ['track:u', 'track:a', 'track:s'],
      ],
    );
  });

  test('a loaded single that gets an album leaves the live rows of a snapshot '
      'of singles', () async {
    final (db, _, pager) = await _setUp();
    final token = await pager.capture(
      downloadedOnly: false,
      kind: MediaKind.singles,
    );
    final loaded = (await _page(pager, token)).items;
    final live = StreamIterator(
      pager
          .watchLoaded(token, () => [for (final row in loaded) row.ref])
          .map((read) => read.rows.map(keyOf).toList()),
    );
    addTearDown(live.cancel);

    await live.moveNext();
    expect(live.current, ['track:u', 'track:s']);
    await (db.update(db.trackmetadata)..where((t) => t.uuidId.equals('u')))
        .write(const TrackmetadataCompanion(albumId: Value(2)));
    await live.moveNext();
    expect(live.current, ['track:s']);
  });
}

void _playsTests() {
  test('a further play changes the plays of a new snapshot only, not those of '
      'a further page or of the loaded rows of the old one', () async {
    final (_, seed, pager) = await _setUp();
    Future<HistorySnapshotToken> capture() =>
        pager.capture(downloadedOnly: false, kind: MediaKind.artists);
    List<(String, int?)> playsOf(List<ResolvedRecent> rows) => [
      for (final row in rows) (keyOf(row), row.plays),
    ];

    final old = await capture();
    final first = await _page(pager, old, limit: 1, withPlays: true);
    expect(playsOf(first.items), [('artist:2', 1)]);
    final live = StreamIterator(
      pager
          .watchLoaded(old, () => [first.items.single.ref], withPlays: true)
          .map((read) => playsOf(read.rows)),
    );
    addTearDown(live.cancel);
    await live.moveNext();
    expect(live.current, [('artist:2', 1)]);

    await seed.play('a', seconds: 60);
    await live.moveNext();
    await seed.play('b', seconds: 60);
    await live.moveNext();
    expect(live.current, [('artist:2', 1)]);
    final second = await _page(
      pager,
      old,
      after: first.nextCursor,
      limit: 1,
      withPlays: true,
    );
    expect(playsOf(second.items), [('artist:1', 0)]);

    final fresh = await _page(pager, await capture(), withPlays: true);
    expect(playsOf(fresh.items), [('artist:2', 2), ('artist:1', 1)]);
  });
}

void main() {
  _tokenTests();
  _playsTests();
}
