// The recents of one kind, in the page read and in the live list.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/recently_played_repository.dart';

import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';
import 'recents_keys.dart';

const _everyEvent = 1 << 40;

Future<(AppDatabase, CatalogSeed)> _database() async {
  final db = testDatabase();
  await seedTestBinding(db, instanceId: 'srv-1', reconciled: true);
  return (db, CatalogSeed(db));
}

/// Taps of every kind, among them two single groupings (2 and 4) played as a
/// whole and a track on no album (e). Track f was played, never tapped.
Future<void> _seedSmallHistory(CatalogSeed seed) async {
  await seed.artist(1, 'Aria');
  await seed.artist(2, 'Bram');
  await seed.album(1, artistId: 1, name: 'One');
  await seed.album(2, artistId: 1, single: true);
  await seed.album(3, artistId: 2, name: 'Three');
  await seed.album(4, artistId: 2, single: true);
  await seed.track('a', artistId: 1, albumId: 1, downloaded: true);
  await seed.track('b', artistId: 2, albumId: 3);
  await seed.track('c', artistId: 1, albumId: 2, downloaded: true);
  await seed.track('d', artistId: 2, albumId: 4);
  await seed.track('e', artistId: 2);
  await seed.track('f', artistId: 1, albumId: 2, downloaded: true);

  await seed.play('f', seconds: 100, at: 999);
  await seed.click('track', 'd', at: 990);
  await seed.click('album', 'srv-1:4', at: 980);
  await seed.click('artist', 'srv-1:1', at: 970);
  await seed.click('album', 'srv-1:1', at: 960);
  await seed.click('track', 'a', at: 950);
  await seed.click('album', 'srv-1:2', at: 940);
  await seed.click('track', 'e', at: 930);
  await seed.click('track', 'c', at: 920);
  await seed.click('artist', 'srv-1:2', at: 910);
  await seed.click('album', 'srv-1:3', at: 900);
  await seed.click('track', 'b', at: 890);
}

const _cases = [
  (MediaKind.artists, false, ['artist:1', 'artist:2']),
  (MediaKind.artists, true, ['artist:1']),
  (MediaKind.albums, false, ['album:1', 'album:3']),
  (MediaKind.albums, true, ['album:1']),
  (MediaKind.singles, false, ['track:d', 'track:c']),
  (MediaKind.singles, true, ['track:c']),
  (
    MediaKind.tracks,
    false,
    ['track:d', 'track:a', 'track:e', 'track:c', 'track:b'],
  ),
  (MediaKind.tracks, true, ['track:a', 'track:c']),
];

void _membershipTests() {
  group('only the played', () {
    for (final (kind, downloadedOnly, expected) in _cases) {
      final label = '${kind.name}, downloadedOnly: $downloadedOnly';

      test('$label, in the page read and in the live list', () async {
        final (db, seed) = await _database();
        await _seedSmallHistory(seed);
        final repo = RecentlyPlayedRepository(db, BrowseRepository(db));

        final page = await repo.page(
          boundaryLocalId: _everyEvent,
          limit: 20,
          downloadedOnly: downloadedOnly,
          kind: kind,
        );
        final live = await repo
            .watchRecent(downloadedOnly: downloadedOnly, kind: kind)
            .first;

        expect(page.map(keyOf), expected);
        expect(live.map(keyOf), expected);
      });
    }
  });
}

/// Three rounds of taps at one time each, the highest number newest. Within a
/// round the event uuid puts the artist first, then the album, the single
/// grouping as a whole, its track and the album's track.
Future<void> _seedRounds(CatalogSeed seed) async {
  for (var n = 1; n <= 3; n++) {
    await seed.artist(n, 'Artist $n');
    await seed.album(10 + n, artistId: n, name: 'Album $n');
    await seed.album(20 + n, artistId: n, single: true);
    await seed.track('t$n', artistId: n, albumId: 10 + n);
    await seed.track('s$n', artistId: n, albumId: 20 + n);
    for (final (i, (type, ref)) in [
      ('track', 't$n'),
      ('track', 's$n'),
      ('album', 'srv-1:${20 + n}'),
      ('album', 'srv-1:${10 + n}'),
      ('artist', 'srv-1:$n'),
    ].indexed) {
      await seed.click(type, ref, at: n * 100, eventUuid: 'round-$n-$i');
    }
  }
}

const _pagesOfTwo = {
  MediaKind.artists: [
    ['artist:3', 'artist:2'],
    ['artist:1'],
  ],
  MediaKind.albums: [
    ['album:13', 'album:12'],
    ['album:11'],
  ],
  MediaKind.singles: [
    ['track:s3', 'track:s2'],
    ['track:s1'],
  ],
  MediaKind.tracks: [
    ['track:s3', 'track:t3'],
    ['track:s2', 'track:t2'],
    ['track:s1', 'track:t1'],
  ],
};

void _pagingTests() {
  group('pages of two among entries of other kinds', () {
    for (final kind in MediaKind.values) {
      test('are full and give every one of the ${kind.name} once', () async {
        final (db, seed) = await _database();
        await _seedRounds(seed);
        final repo = RecentlyPlayedRepository(db, BrowseRepository(db));

        final pages = <List<String>>[];
        RecentRef? after;
        while (true) {
          final page = await repo.page(
            boundaryLocalId: _everyEvent,
            after: after,
            limit: 2,
            kind: kind,
          );
          if (page.isEmpty) break;
          pages.add(page.map(keyOf).toList());
          after = page.last.ref;
        }

        expect(pages, _pagesOfTwo[kind]);
      });
    }
  });
}

void main() {
  _membershipTests();
  _pagingTests();
}
