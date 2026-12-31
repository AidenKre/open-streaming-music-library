import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/test_database.dart';
import 'catalog_seed.dart';
import 'list_row_keys.dart';

late AppDatabase _db;
late BrowseRepository _repo;
late CatalogSeed _seed;

/// How the track lists order what is equal in their first key. Expected orders
/// are written out by hand; the uuids run against them.
void main() {
  setUp(() {
    _db = testDatabase();
    _repo = BrowseRepository(_db);
    _seed = CatalogSeed(_db);
  });

  _withoutNumbersTests();
  _byArtistTests();
  _addedTogetherTests();
  _pagesTests();
}

ListQuery _tracksBy(LibrarySort sort) =>
    ListQuery(kind: MediaKind.tracks, sort: sort);

/// Expects the tracks by [sort] in the order [uuids], in the list and in the
/// queue it plays.
Future<void> _expectOrder(LibrarySort sort, List<String> uuids) async {
  final query = _tracksBy(sort);
  expect(await watchRowKeys(_repo, query).first, uuids, reason: 'list');
  expect(await _repo.getListTrackUuids(query), uuids, reason: 'queue');
}

void _withoutNumbersTests() {
  group('in the whole library, tracks without numbers stand by title:', () {
    test("an artist's singles", () async {
      await _seed.artist(1, 'Ann');
      for (final (uuid, albumId, title) in [
        ('u5', 11, 'moon'),
        ('u1', 10, 'Zebra'),
        ('u9', 12, 'Apple'),
      ]) {
        await _seed.album(albumId, artistId: 1, single: true);
        await _seed.track(
          uuid,
          artistId: 1,
          albumId: albumId,
          artistName: 'Ann',
          title: title,
          unknown: {'album', 'track_number', 'disc_number'},
        );
      }

      await _expectOrder(LibrarySort.album, ['u9', 'u5', 'u1']);
    });

    test('an album', () async {
      await _seed.artist(1, 'Ann');
      await _seed.album(10, artistId: 1, name: 'Demos');
      for (final (uuid, title) in [
        ('u5', 'moon'),
        ('u1', 'Zebra'),
        ('u9', 'Apple'),
      ]) {
        await _seed.track(
          uuid,
          artistId: 1,
          albumId: 10,
          artistName: 'Ann',
          albumName: 'Demos',
          title: title,
          unknown: {'track_number', 'disc_number'},
        );
      }

      await _expectOrder(LibrarySort.album, ['u9', 'u5', 'u1']);
    });
  });
}

void _byArtistTests() {
  group("by artist, on albums of others too, one artist's titles", () {
    test('run from A to Z once', () async {
      for (final (uuid, albumArtist, title) in [
        ('a', 5, 'We Will Rock You'),
        ('b', 1, 'Under Pressure'),
        ('c', 5, 'Bohemian Rhapsody'),
        ('d', 99, 'Another One Bites the Dust'),
      ]) {
        await _seed.track(
          uuid,
          artistId: albumArtist,
          artistName: 'Queen',
          title: title,
        );
      }

      await _expectOrder(LibrarySort.artist, ['d', 'c', 'b', 'a']);
    });

    test('do not mix with those of a name that differs by "The"', () async {
      for (final (uuid, name, title) in [
        ('a', 'The Band', 'Dot'),
        ('b', 'The Band', 'Bye'),
        ('c', 'Band', 'Cry'),
        ('d', 'Band', 'Ask'),
      ]) {
        await _seed.track(uuid, artistId: 99, artistName: name, title: title);
      }

      await _expectOrder(LibrarySort.artist, ['d', 'c', 'b', 'a']);
    });
  });
}

void _addedTogetherTests() {
  group('by the time added, tracks of one time', () {
    test('stand and play from 1 to 12', () async {
      const uuids = 'lkjihgfedcba';
      for (var number = 1; number <= 12; number++) {
        await _seed.track(
          uuids[number - 1],
          artistId: 1,
          albumId: 10,
          trackNumber: number,
          createdAt: 50,
        );
      }

      await _expectOrder(LibrarySort.dateAdded, uuids.split(''));
    });

    test('stand album by album, by disc, number and title, below what is '
        'newer', () async {
      for (final (uuid, albumId, disc, number, title, createdAt) in [
        ('a', 20, 1, null, 'Zebra', 50),
        ('b', 20, 1, null, 'apple', 50),
        ('c', 10, 2, 1, 'Third', 50),
        ('d', 10, 1, 2, 'Second', 50),
        ('e', 10, 1, 1, 'Start', 50),
        ('f', 30, 1, 1, 'Newer', 51),
      ]) {
        await _seed.track(
          uuid,
          artistId: 1,
          albumId: albumId,
          discNumber: disc,
          trackNumber: number ?? 1,
          title: title,
          createdAt: createdAt,
          unknown: {if (number == null) 'track_number'},
        );
      }

      await _expectOrder(LibrarySort.dateAdded, 'fedcba'.split(''));
    });
  });
}

/// Four singles of Ann, and a compilation (album 90) with one more song of
/// hers. All but `a` have one year and were added at one time.
Future<void> _seedTies() async {
  for (final (uuid, artistId, artist, albumId, number, title) in [
    ('a', 1, 'Ann', 103, null, 'Zoo'),
    ('b', 1, 'Ann', 102, null, 'Moon'),
    ('c', 9, 'Band', 90, 4, 'Echo'),
    ('d', 9, 'The Band', 90, 3, 'Echo'),
    ('e', 9, 'Band', 90, 1, 'Sun'),
    ('f', 9, 'Ann', 90, 2, 'Dawn'),
    ('g', 1, 'Ann', 101, null, 'Apple'),
    ('h', 1, 'Ann', 100, null, 'Moon'),
  ]) {
    await _seed.track(
      uuid,
      artistId: artistId,
      albumId: albumId,
      artistName: artist,
      trackNumber: number ?? 1,
      title: title,
      year: uuid == 'a' ? null : 2000,
      createdAt: uuid == 'a' ? 51 : 50,
      unknown: {
        if (number == null) ...{'album', 'track_number'},
      },
    );
  }
  await _seed.play('a', seconds: 180, at: 10);
  await _seed.play('d', seconds: 180, at: 10);
}

void _pagesTests() {
  test('in every order, each page goes on where the one before it '
      'ended', () async {
    await _seedTies();

    for (final (sort, uuids) in [
      (LibrarySort.title, 'gfcdbhea'),
      (LibrarySort.artist, 'gfbhaced'),
      (LibrarySort.year, 'gfcdbhea'),
      (LibrarySort.dateAdded, 'aefdchgb'),
      (LibrarySort.recentlyPlayed, 'dagfcbhe'),
      (LibrarySort.album, 'gbhafedc'),
    ]) {
      for (final limit in [1, 3]) {
        final paged = [
          for (var offset = 0; offset < 9; offset += limit)
            ...await watchRowKeys(
              _repo,
              _tracksBy(sort),
              limit: limit,
              offset: offset,
            ).first,
        ];
        expect(paged.join(), uuids, reason: '${sort.name}, pages of $limit');
      }
    }
  });
}
