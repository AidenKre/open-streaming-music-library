import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/test_database.dart';
import 'catalog_seed.dart';
import 'recently_added_keys.dart';

late AppDatabase _db;
late BrowseRepository _repo;
late CatalogSeed _seed;

void main() {
  setUp(() {
    _db = testDatabase();
    _repo = BrowseRepository(_db);
    _seed = CatalogSeed(_db);
  });

  _newestFirstTests();
  _membershipTests();
  _rowTests();
  _sortTests();
  _pageTests();
  _liveTests();
}

/// Adds one track; its artist and album are seeded by the caller.
Future<void> _track(
  String uuid, {
  required int createdAt,
  int? artistId,
  int? albumId,
  String? title,
  String? artist,
  int? year,
  int? art,
}) async {
  await _db
      .into(_db.tracks)
      .insert(
        TracksCompanion(
          uuidId: Value(uuid),
          createdAt: Value(createdAt),
          lastUpdated: const Value(0),
          revision: const Value(1),
        ),
      );
  await _db
      .into(_db.trackmetadata)
      .insert(
        TrackmetadataCompanion(
          uuidId: Value(uuid),
          title: Value(title),
          artist: Value(artist),
          artistId: Value(artistId),
          albumId: Value(albumId),
          year: Value(year),
          hasAlbumArt: Value(art != null),
          coverArtId: Value(art),
        ),
      );
}

ListQuery _newest(MediaKind kind) =>
    ListQuery(kind: kind, sort: LibrarySort.dateAdded);

Future<List<String>> _keys(
  MediaKind kind, {
  LibrarySort sort = LibrarySort.dateAdded,
  int? limit,
  int offset = 0,
}) => recentlyAddedKeys(_repo, kind, sort: sort, limit: limit, offset: offset);

Future<List<(String, int)>> _added(MediaKind kind) async {
  final rows = await _repo.watchRecentlyAdded(_newest(kind)).first;
  return [for (final row in rows) (recentlyAddedKey(row), row.addedAt)];
}

/// Artist 1 has one new track among old ones; artist 2 has more tracks, all
/// newer than artist 1's old ones. Albums 10 and 20 likewise.
Future<void> _seedOldAndNew() async {
  await _seed.artist(1, 'Zed');
  await _seed.artist(2, 'Amy');
  await _seed.album(10, artistId: 1, name: 'Zulu');
  await _seed.album(20, artistId: 2, name: 'Alpha');
  await _track('a-old', artistId: 1, albumId: 10, createdAt: 10);
  await _track('b-new', artistId: 1, albumId: 10, createdAt: 100);
  await _track('c-mid', artistId: 2, albumId: 20, createdAt: 50);
  await _track('d-mid', artistId: 2, albumId: 20, createdAt: 60);
  await _track('e-mid', artistId: 2, albumId: 20, createdAt: 70);
}

void _newestFirstTests() {
  group('recently added order', () {
    test('an artist ranks by its newest track and appears once', () async {
      await _seedOldAndNew();

      expect(await _added(MediaKind.artists), [
        ('artist:1', 100),
        ('artist:2', 70),
      ]);
    });

    test('an album ranks by its newest track and appears once', () async {
      await _seedOldAndNew();

      expect(await _added(MediaKind.albums), [
        ('album:10', 100),
        ('album:20', 70),
      ]);
    });

    test('tracks are newest first, with no time window', () async {
      await _track('epoch', createdAt: 0);
      await _track('recent', createdAt: 1800000000);
      await _track('older', createdAt: 1000);

      expect(await _added(MediaKind.tracks), [
        ('recent', 1800000000),
        ('older', 1000),
        ('epoch', 0),
      ]);
    });

    test('equal times are ordered by id or uuid', () async {
      for (final id in [3, 1, 2]) {
        await _seed.artist(id, 'Artist ${4 - id}');
        await _seed.album(id * 10, artistId: id, name: 'Album ${4 - id}');
        await _seed.album(id * 100, artistId: id, single: true);
        await _track('lp$id', artistId: id, albumId: id * 10, createdAt: 5);
        await _track('one$id', artistId: id, albumId: id * 100, createdAt: 5);
      }

      expect(await _keys(MediaKind.artists), [
        'artist:1',
        'artist:2',
        'artist:3',
      ]);
      expect(await _keys(MediaKind.albums), [
        'album:10',
        'album:20',
        'album:30',
      ]);
      expect(await _keys(MediaKind.singles), ['one1', 'one2', 'one3']);
      expect(await _keys(MediaKind.tracks), [
        'lp1',
        'lp2',
        'lp3',
        'one1',
        'one2',
        'one3',
      ]);
    });
  });
}

void _membershipTests() {
  group('recently added kinds', () {
    Future<void> seed() async {
      await _seed.artist(1, 'With an album');
      await _seed.artist(2, 'Singles only');
      await _seed.artist(3, 'No tracks');
      await _seed.album(10, artistId: 1, name: 'Long Play');
      await _seed.album(11, artistId: 1, name: 'No tracks');
      await _seed.album(20, artistId: 2, single: true);
      await _track('lp', artistId: 1, albumId: 10, createdAt: 10);
      await _track('one', artistId: 2, albumId: 20, createdAt: 20);
      await _track('bare', createdAt: 30);
    }

    test('albums leave out single groupings and albums without a '
        'track', () async {
      await seed();

      expect(await _keys(MediaKind.albums), ['album:10']);
    });

    test('artists include one with only singles and leave out one without a '
        'track', () async {
      await seed();

      expect(await _keys(MediaKind.artists), ['artist:2', 'artist:1']);
    });

    test('tracks hold every track and singles only the grouped ones', () async {
      await seed();

      expect(await _keys(MediaKind.tracks), ['bare', 'one', 'lp']);
      expect(await _added(MediaKind.singles), [('one', 20)]);
    });

    test(
      'singles are the rows of the singles list, in the same order',
      () async {
        await _seed.artist(1, 'Owner');
        await _seed.album(10, artistId: 1, single: true);
        for (final (uuid, title, artist, year, createdAt) in [
          ('a', 'beta', 'Cy', 2022, 30),
          ('b', 'Alpha', 'cy', 2024, 10),
          ('c', 'Gamma', 'Bo', 2019, 40),
          ('d', null, null, null, 20),
        ]) {
          await _track(
            uuid,
            artistId: 1,
            albumId: 10,
            title: title,
            artist: artist,
            year: year,
            createdAt: createdAt,
          );
        }

        for (final sort in [
          LibrarySort.title,
          LibrarySort.artist,
          LibrarySort.year,
          LibrarySort.dateAdded,
        ]) {
          final singles = await _repo
              .watchTrackRows(ListQuery(kind: MediaKind.singles, sort: sort))
              .first;

          expect(await _keys(MediaKind.singles, sort: sort), [
            for (final track in singles) track.uuidId,
          ], reason: sort.name);
        }
      },
    );
  });
}

void _rowTests() {
  group('recently added rows', () {
    test('carry the same artist, album and track as the library', () async {
      await _seed.artist(1, 'Mira');
      await _seed.album(10, artistId: 1, name: 'Harbour', year: 2001);
      await _track(
        'lp',
        artistId: 1,
        albumId: 10,
        title: 'Bells',
        art: 7,
        createdAt: 10,
      );

      final artist =
          (await _repo.watchRecentlyAdded(_newest(MediaKind.artists)).first)
                  .single
              as RecentlyAddedArtist;
      final album =
          (await _repo.watchRecentlyAdded(_newest(MediaKind.albums)).first)
                  .single
              as RecentlyAddedAlbum;
      final track =
          (await _repo.watchRecentlyAdded(_newest(MediaKind.tracks)).first)
                  .single
              as RecentlyAddedTrack;

      expect(artist.artist.name, 'Mira');
      expect(artist.artist.coverArtId, 7);
      expect(album.album.name, 'Harbour');
      expect(album.album.artist, 'Mira');
      expect(album.album.artistId, 1);
      expect(album.album.year, 2001);
      expect(album.album.coverArtId, 7);
      expect(album.album.isSingleGrouping, isFalse);
      expect(track.track.title, 'Bells');
      expect(track.track.createdAt, 10);
      expect(track.track.duration, isNull);
    });
  });
}

void _sortTests() {
  group('recently added sort', () {
    /// Names, owners, years and added times each give a different order.
    Future<void> seed() async {
      await _seed.artist(1, 'Cara');
      await _seed.artist(2, 'abel');
      await _seed.artist(3, 'Bram');
      await _seed.album(10, artistId: 1, name: 'alpha', year: 2020);
      await _seed.album(20, artistId: 2, name: 'Gamma', year: 2010);
      await _seed.album(30, artistId: 3, name: 'Beta');
      await _seed.album(40, artistId: 2, year: 2000);
      for (final (uuid, albumId, artistId, title, artist, year, createdAt) in [
        ('t1', 10, 1, 'alpha', 'Cara', 2020, 30),
        ('t2', 20, 2, 'Gamma', 'abel', 2010, 40),
        ('t3', 30, 3, 'Beta', 'Bram', null, 20),
        ('t4', 40, 2, null, null, 2000, 10),
      ]) {
        await _track(
          uuid,
          artistId: artistId,
          albumId: albumId,
          title: title,
          artist: artist,
          year: year,
          createdAt: createdAt,
        );
      }
    }

    for (final (sort, expected) in [
      (LibrarySort.dateAdded, [20, 10, 30, 40]),
      (LibrarySort.title, [10, 30, 20, 40]),
      (LibrarySort.artist, [20, 40, 30, 10]),
      (LibrarySort.year, [40, 20, 10, 30]),
    ]) {
      test('${sort.name} orders albums', () async {
        await seed();

        expect(await _keys(MediaKind.albums, sort: sort), [
          for (final id in expected) 'album:$id',
        ]);
      });
    }

    for (final (sort, expected) in [
      (LibrarySort.dateAdded, ['t2', 't1', 't3', 't4']),
      (LibrarySort.title, ['t1', 't3', 't2', 't4']),
      (LibrarySort.artist, ['t2', 't3', 't1', 't4']),
      (LibrarySort.year, ['t4', 't2', 't1', 't3']),
    ]) {
      test('${sort.name} orders tracks', () async {
        await seed();

        expect(await _keys(MediaKind.tracks, sort: sort), expected);
      });
    }

    test('artists order by newest track, or by name in every other '
        'sort', () async {
      await seed();

      expect(await _keys(MediaKind.artists), [
        'artist:2',
        'artist:1',
        'artist:3',
      ]);
      for (final sort in [
        LibrarySort.title,
        LibrarySort.artist,
        LibrarySort.year,
      ]) {
        expect(await _keys(MediaKind.artists, sort: sort), [
          'artist:2',
          'artist:3',
          'artist:1',
        ], reason: sort.name);
      }
    });
  });
}

/// Five artists, each with one album track and one single.
Future<void> _seedPages() async {
  for (var i = 1; i <= 5; i++) {
    await _seed.artist(i, 'Artist $i');
    await _seed.album(i * 10, artistId: i, name: 'Album $i');
    await _seed.album(i * 100, artistId: i, single: true);
    await _track('one$i', artistId: i, albumId: i * 100, createdAt: i * 10);
    await _track('lp$i', artistId: i, albumId: i * 10, createdAt: i * 10 + 1);
  }
}

void _pageTests() {
  group('recently added page', () {
    for (final (kind, all) in [
      (
        MediaKind.artists,
        ['artist:5', 'artist:4', 'artist:3', 'artist:2', 'artist:1'],
      ),
      (
        MediaKind.albums,
        ['album:50', 'album:40', 'album:30', 'album:20', 'album:10'],
      ),
      (MediaKind.singles, ['one5', 'one4', 'one3', 'one2', 'one1']),
      (
        MediaKind.tracks,
        [
          'lp5',
          'one5',
          'lp4',
          'one4',
          'lp3',
          'one3',
          'lp2',
          'one2',
          'lp1',
          'one1',
        ],
      ),
    ]) {
      test('${kind.name}: first, last and past-the-end pages', () async {
        await _seedPages();
        final last = (all.length - 1) ~/ 3 * 3;

        expect(await _keys(kind), all);
        expect(await _keys(kind, limit: 3), all.sublist(0, 3));
        expect(
          await _keys(kind, limit: 3, offset: 3),
          all.skip(3).take(3).toList(),
        );
        expect(await _keys(kind, limit: 3, offset: last), all.sublist(last));
        expect(await _keys(kind, limit: 3, offset: all.length), isEmpty);
        expect(await _keys(kind, limit: 3, offset: all.length + 7), isEmpty);
        expect(await _keys(kind, offset: 2), all.sublist(2));
      });
    }

    test('is cut after the sort', () async {
      await _seedPages();

      expect(
        await _keys(
          MediaKind.albums,
          sort: LibrarySort.title,
          limit: 2,
          offset: 1,
        ),
        ['album:20', 'album:30'],
      );
    });
  });
}

void _liveTests() {
  group('recently added live list', () {
    for (final (kind, before, after) in [
      (MediaKind.artists, ['artist:2', 'artist:1'], ['artist:1', 'artist:2']),
      (MediaKind.albums, ['album:20', 'album:10'], ['album:10', 'album:20']),
      (MediaKind.tracks, ['b', 'a'], ['c', 'b', 'a']),
    ]) {
      test('${kind.name} re-rank when a track is added', () async {
        for (final (id, uuid) in [(1, 'a'), (2, 'b')]) {
          await _seed.artist(id, 'Artist $id');
          await _seed.album(id * 10, artistId: id, name: 'Album $id');
          await _track(uuid, artistId: id, albumId: id * 10, createdAt: id);
        }
        final lists = StreamIterator(
          _repo
              .watchRecentlyAdded(_newest(kind))
              .map((rows) => rows.map(recentlyAddedKey).toList()),
        );
        addTearDown(lists.cancel);

        expect(await lists.moveNext(), isTrue);
        expect(lists.current, before);

        await _db.transaction(
          () => _track('c', artistId: 1, albumId: 10, createdAt: 3),
        );
        expect(await lists.moveNext(), isTrue);
        expect(lists.current, after);
      });
    }
  });
}
