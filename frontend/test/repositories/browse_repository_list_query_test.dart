import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/library_seed.dart' show markDownloaded;
import '../helpers/test_database.dart';
import 'catalog_seed.dart';
import 'recently_added_keys.dart';
import 'sorts_of_every_kind.dart';

late AppDatabase _db;
late BrowseRepository _repo;
late CatalogSeed _seed;

/// The library lists, over a real in-memory database. Expected rows are
/// written out by hand; ids run against the names.
void main() {
  setUp(() {
    _db = testDatabase();
    _repo = BrowseRepository(_db);
    _seed = CatalogSeed(_db);
  });

  _kindTests();
  _sortTests();
  _narrowingTests();
  _pageTests();
  _artistOrderTests();
  _searchTests();
  _bestMatchTests();
  _liveCountTests();
  _livePlayTests();
  _liveDownloadTests();
}

/// The rows of any list: artist and album ids, or track uuids.
Stream<List<Object>> _watch(ListQuery query, {int? limit, int offset = 0}) =>
    switch (query.kind) {
      MediaKind.artists =>
        _repo
            .watchArtistRows(query, limit: limit, offset: offset)
            .map((rows) => [for (final artist in rows) artist.id]),
      MediaKind.albums =>
        _repo
            .watchAlbumRows(query, limit: limit, offset: offset)
            .map((rows) => [for (final album in rows) album.id]),
      MediaKind.singles || MediaKind.tracks =>
        _repo
            .watchTrackRows(query, limit: limit, offset: offset)
            .map((rows) => [for (final track in rows) track.uuidId]),
    };

Future<List<Object>> _rows(ListQuery query, {int? limit, int offset = 0}) =>
    _watch(query, limit: limit, offset: offset).first;

/// Expects the whole list of [query] and its count.
Future<void> _expectList(ListQuery query, List<Object> expected) async {
  final reason = '${query.kind.name} by ${query.sort.name}';
  expect(await _rows(query), expected, reason: reason);
  expect(
    await _repo.watchCount(query).first,
    expected.length,
    reason: '$reason: count',
  );
}

/// The next value of a live list.
Future<T> _next<T>(StreamIterator<T> values) async {
  expect(await values.moveNext(), isTrue);
  return values.current;
}

StreamIterator<T> _listen<T>(Stream<T> stream) {
  final values = StreamIterator(stream);
  addTearDown(values.cancel);
  return values;
}

void _kindTests() {
  group('library list kinds', () {
    test('albums leave single groupings out, and artists with only singles '
        'are listed', () async {
      await _seed.artist(1, 'Loose');
      await _seed.artist(2, 'Band');
      await _seed.artist(3, 'No tracks');
      await _seed.album(10, artistId: 1, single: true);
      await _seed.album(20, artistId: 2, name: 'One Song');
      await _seed.album(21, artistId: 2, name: 'No tracks');
      await _seed.track('one', artistId: 1, albumId: 10);
      await _seed.track('named', artistId: 2, albumId: 20);
      await _seed.track('bare', title: 'Bare');

      await _expectList(ListQuery(kind: MediaKind.artists), [2, 1]);
      await _expectList(ListQuery(kind: MediaKind.albums), [20]);
      await _expectList(ListQuery(kind: MediaKind.singles), ['one']);
      await _expectList(ListQuery(kind: MediaKind.tracks), [
        'bare',
        'named',
        'one',
      ]);
    });

    test('a list refuses a query of another kind', () {
      for (final (watch, kinds) in [
        (_repo.watchArtistRows, {MediaKind.artists}),
        (_repo.watchAlbumRows, {MediaKind.albums}),
        (_repo.watchTrackRows, {MediaKind.singles, MediaKind.tracks}),
      ]) {
        for (final kind in MediaKind.values.toSet().difference(kinds)) {
          expect(
            () => watch(ListQuery(kind: kind)),
            throwsArgumentError,
            reason: kind.name,
          );
        }
      }
    });
  });
}

/// Every order gives each kind another sequence. `g` has no title, artist or
/// year, `c` no year, album 11 no name and album 20 no year.
Future<void> _seedSorts() async {
  const artists = {1: 'Cleo', 2: 'The Birds', 3: 'Abel', 4: 'Dora'};
  for (final MapEntry(key: id, value: name) in artists.entries) {
    await _seed.artist(id, name);
  }
  const albums = {
    10: (1, 'Night Swim', 2010),
    11: (1, null, 2005),
    20: (2, 'Amber', null),
    30: (3, 'Moss', 1999),
    31: (3, 'Blue Hour', 2015),
  };
  for (final MapEntry(key: id, value: (artist, name, year)) in albums.entries) {
    await _seed.album(id, artistId: artist, name: name, year: year);
  }
  for (final (id, artist, year) in [
    (100, 1, 2020),
    (300, 3, 2012),
    (400, 4, 2001),
    (401, 4, null),
  ]) {
    await _seed.album(id, artistId: artist, year: year, single: true);
  }
  for (final (uuid, artist, album, title, year, createdAt, number) in [
    ('a', 1, 10, 'Zephyr', 2010, 50, 2),
    ('b', 1, 10, 'Dune', 2010, 20, 1),
    ('c', 2, 20, 'mist', null, 90, 1),
    ('d', 3, 30, 'Arrow', 1999, 10, 1),
    ('e', 3, 31, 'Kite', 2015, 60, 1),
    ('f', 4, 400, 'canal', 2001, 30, 1),
    ('g', 4, 401, null, null, 40, 1),
    ('h', 1, 100, 'Ember', 2020, 80, 1),
    ('i', 1, 11, 'Quill', 2005, 5, 1),
    ('j', 3, 300, 'Basalt', 2012, 65, 1),
  ]) {
    final albumName = albums[album]?.$2;
    await _seed.track(
      uuid,
      artistId: artist,
      albumId: album,
      title: title,
      artistName: artists[artist],
      albumName: albumName,
      year: year,
      createdAt: createdAt,
      trackNumber: number,
      unknown: {
        if (title == null) ...{'title', 'artist'},
        if (albumName == null) 'album',
      },
    );
  }
  // The newer listen of `a` is stored first. Taps are no listens.
  await _seed.click('track', 'a', at: 250, kind: 'play');
  await _seed.click('track', 'a', at: 100, kind: 'play');
  await _seed.click('track', 'd', at: 300, kind: 'play');
  await _seed.click('track', 'g', at: 200, kind: 'play');
  await _seed.click('track', 'b', at: 900);
  await _seed.click('album', '20', at: 950);
  await _seed.click('artist', '2', at: 960);
}

void _sortTests() {
  group('library list sort', () {
    for (final (kind, sort, expected)
        in <(MediaKind, LibrarySort, List<Object>)>[
          (MediaKind.artists, LibrarySort.title, [3, 2, 1, 4]),
          (MediaKind.artists, LibrarySort.artist, [3, 2, 1, 4]),
          (MediaKind.artists, LibrarySort.year, [3, 2, 1, 4]),
          (MediaKind.artists, LibrarySort.dateAdded, [2, 1, 3, 4]),
          (MediaKind.artists, LibrarySort.recentlyPlayed, [3, 1, 4, 2]),
          (MediaKind.albums, LibrarySort.title, [20, 31, 30, 10, 11]),
          (MediaKind.albums, LibrarySort.artist, [31, 30, 20, 10, 11]),
          (MediaKind.albums, LibrarySort.year, [30, 11, 10, 31, 20]),
          (MediaKind.albums, LibrarySort.dateAdded, [20, 31, 10, 30, 11]),
          (MediaKind.albums, LibrarySort.recentlyPlayed, [30, 10, 20, 31, 11]),
          (MediaKind.singles, LibrarySort.title, ['j', 'f', 'h', 'g']),
          (MediaKind.singles, LibrarySort.artist, ['j', 'h', 'f', 'g']),
          (MediaKind.singles, LibrarySort.year, ['f', 'j', 'h', 'g']),
          (MediaKind.singles, LibrarySort.dateAdded, ['h', 'j', 'g', 'f']),
          (MediaKind.singles, LibrarySort.recentlyPlayed, ['g', 'j', 'f', 'h']),
          (MediaKind.tracks, LibrarySort.title, [..._letters('djfbheciag')]),
          (MediaKind.tracks, LibrarySort.artist, [..._letters('djecbhiafg')]),
          (MediaKind.tracks, LibrarySort.year, [..._letters('dfibajehcg')]),
          (
            MediaKind.tracks,
            LibrarySort.dateAdded,
            [..._letters('chjeagfbdi')],
          ),
          (
            MediaKind.tracks,
            LibrarySort.recentlyPlayed,
            [..._letters('dagjfbheci')],
          ),
          (MediaKind.tracks, LibrarySort.album, [..._letters('edjcbahifg')]),
        ]) {
      test('${kind.name} by ${sort.name}', () async {
        await _seedSorts();
        await _expectList(ListQuery(kind: kind, sort: sort), expected);
      });
    }
  });
}

/// One-letter uuids.
List<String> _letters(String uuids) => uuids.split('');

/// Per row one album track `lp<id>` and one single `one<id>`, of one title.
Future<void> _seedNarrowing() async {
  await _seed.artist(1, 'Cleo');
  await _seed.artist(2, 'Abel');
  await _seed.artist(3, 'Bea');
  for (final (id, artist, name, year, downloaded, damaged) in [
    (10, 1, 'Night Swim', 2010, true, false),
    (12, 1, 'Night Tide', 2001, true, false),
    (13, 1, 'Night Cap', 2007, false, false),
    (14, 1, 'Day', 2003, true, false),
    (15, 1, 'Night Ash', 2002, false, true),
    (20, 2, 'Night Bus', 2005, true, false),
    (30, 3, 'Dawn', 2004, false, false),
  ]) {
    await _seed.album(id, artistId: artist, name: name, year: year);
    await _seed.album(id * 10, artistId: artist, year: year, single: true);
    for (final (uuid, album) in [('lp$id', id), ('one$id', id * 10)]) {
      await _seed.track(
        uuid,
        artistId: artist,
        albumId: album,
        title: name,
        year: year,
        downloaded: downloaded,
        damaged: damaged,
      );
    }
  }
  await _db.rebuildFtsIndexes();
}

/// What each part of a query leaves of the rows of [_seedNarrowing].
typedef _Narrowed = ({
  String text,
  List<Object> all,
  List<Object> found,
  List<Object> downloaded,
  List<Object> ofArtist,
  List<Object> paged,
  List<Object> together,
  List<Object> togetherPaged,
});

/// The uuids of the album track and the single of each of [ids].
List<Object> _both(List<int> ids) => [
  for (final id in ids) ...['lp$id', 'one$id'],
];

final Map<MediaKind, _Narrowed> _narrowed = {
  MediaKind.artists: (
    text: 'cle',
    all: [2, 3, 1],
    found: [1],
    downloaded: [2, 1],
    ofArtist: [1],
    paged: [3, 1],
    together: [1],
    togetherPaged: [],
  ),
  MediaKind.albums: (
    text: 'night',
    all: [30, 14, 15, 20, 13, 10, 12],
    found: [15, 20, 13, 10, 12],
    downloaded: [14, 20, 10, 12],
    ofArtist: [14, 15, 13, 10, 12],
    paged: [14, 15],
    together: [12, 10],
    togetherPaged: [10],
  ),
  MediaKind.singles: (
    text: 'night',
    all: ['one30', 'one14', 'one15', 'one20', 'one13', 'one10', 'one12'],
    found: ['one15', 'one20', 'one13', 'one10', 'one12'],
    downloaded: ['one14', 'one20', 'one10', 'one12'],
    ofArtist: ['one14', 'one15', 'one13', 'one10', 'one12'],
    paged: ['one14', 'one15'],
    together: ['one12', 'one10'],
    togetherPaged: ['one10'],
  ),
  MediaKind.tracks: (
    text: 'night',
    all: _both([30, 14, 15, 20, 13, 10, 12]),
    found: _both([15, 20, 13, 10, 12]),
    downloaded: _both([14, 20, 10, 12]),
    ofArtist: _both([14, 15, 13, 10, 12]),
    paged: ['one30', 'lp14'],
    together: _both([12, 10]),
    togetherPaged: ['one12'],
  ),
};

void _narrowingTests() {
  group('library list of', () {
    for (final kind in MediaKind.values) {
      final expected = _narrowed[kind]!;

      test('${kind.name}: text, filter, artist and page, each alone', () async {
        await _seedNarrowing();

        for (final blank in ['', '  ']) {
          await _expectList(
            ListQuery(kind: kind, searchText: blank),
            expected.all,
          );
        }
        await _expectList(
          ListQuery(kind: kind, searchText: expected.text),
          expected.found,
        );
        await _expectList(
          ListQuery(kind: kind, filter: LibraryFilter.downloaded),
          expected.downloaded,
        );
        await _expectList(
          ListQuery(kind: kind, artistId: 1),
          expected.ofArtist,
        );
        expect(
          await _rows(ListQuery(kind: kind), limit: 2, offset: 1),
          expected.paged,
        );
      });

      test('${kind.name}: all of them together by year', () async {
        await _seedNarrowing();
        final query = ListQuery(
          kind: kind,
          artistId: 1,
          sort: LibrarySort.year,
          searchText: expected.text,
          filter: LibraryFilter.downloaded,
        );

        await _expectList(query, expected.together);
        expect(await _rows(query, limit: 1, offset: 1), expected.togetherPaged);
      });
    }

    test('downloaded albums and artists show a downloaded cover', () async {
      await _seed.artist(1, 'Cleo');
      await _seed.album(10, artistId: 1, name: 'Moss');
      await _seed.track('a', artistId: 1, albumId: 10, art: 7);
      await _seed.track(
        'b',
        artistId: 1,
        albumId: 10,
        trackNumber: 2,
        art: 8,
        downloaded: true,
      );

      for (final (filter, art) in [
        (LibraryFilter.all, 7),
        (LibraryFilter.downloaded, 8),
      ]) {
        final albums = await _repo
            .watchAlbumRows(ListQuery(kind: MediaKind.albums, filter: filter))
            .first;
        final artists = await _repo
            .watchArtistRows(ListQuery(kind: MediaKind.artists, filter: filter))
            .first;
        expect(albums.single.coverArtId, art, reason: filter.name);
        expect(artists.single.coverArtId, art, reason: filter.name);
      }
    });
  });
}

void _pageTests() {
  group('library list pages of two', () {
    /// Rows that are equal up to their id, not added in its order.
    Future<void> seedEqual() async {
      for (final i in [3, 1, 5, 2, 4]) {
        await _seed.artist(i, 'Echo $i');
        await _seed.album(i * 10, artistId: i, name: 'Echo', year: 2000);
        await _seed.album(i * 100, artistId: i, year: 2000, single: true);
        for (final (uuid, album) in [('lp$i', i * 10), ('one$i', i * 100)]) {
          await _seed.track(
            uuid,
            artistId: i,
            albumId: album,
            title: 'Echo',
            artistName: 'Echo',
            year: 2000,
          );
        }
      }
    }

    for (final (kind, all) in <(MediaKind, List<Object>)>[
      (MediaKind.artists, [1, 2, 3, 4, 5]),
      (MediaKind.albums, [10, 20, 30, 40, 50]),
      (MediaKind.singles, ['one1', 'one2', 'one3', 'one4', 'one5']),
      (
        MediaKind.tracks,
        [
          ...['lp1', 'lp2', 'lp3', 'lp4', 'lp5'],
          ...['one1', 'one2', 'one3', 'one4', 'one5'],
        ],
      ),
    ]) {
      test('${kind.name} of equal values come once each, by id', () async {
        await seedEqual();

        for (final sort in sortsOfEveryKind) {
          final query = ListQuery(kind: kind, sort: sort);
          expect(
            [
              for (var offset = 0; offset < all.length; offset += 2)
                ...await _rows(query, limit: 2, offset: offset),
            ],
            all,
            reason: sort.name,
          );
          expect(
            await _rows(query, limit: 2, offset: all.length),
            isEmpty,
            reason: '${sort.name}, past the end',
          );
        }
      });
    }
  });
}

/// Artist 1: albums whose names and years sort differently, one of unknown
/// year, single groupings of two years, a track on another artist's album and
/// one on no album.
Future<void> _seedArtistOrder() async {
  await _seed.artist(1, 'Cleo');
  await _seed.artist(2, 'Abel');
  for (final (id, artist, name, year) in [
    (2, 1, 'Zulu', 2001),
    (3, 1, 'Middle', null),
    (5, 1, 'beta', 2012),
    (6, 1, 'Alpha', 2012),
    (9, 2, 'Guests', 1990),
  ]) {
    await _seed.album(id, artistId: artist, name: name, year: year);
  }
  await _seed.album(4, artistId: 1, year: 2019, single: true);
  await _seed.album(7, artistId: 1, year: 1995, single: true);
  await _seed.album(8, artistId: 1, single: true);
  for (final (uuid, album, number) in [
    ('a', null, 1),
    ('b', 9, 1),
    ('c', 8, 1),
    ('d', 4, 1),
    ('e', 7, 1),
    ('f', 3, 1),
    ('g', 5, 1),
    ('h', 6, 1),
    ('i', 2, 2),
    ('j', 2, 1),
  ]) {
    await _seed.track(uuid, artistId: 1, albumId: album, trackNumber: number);
  }
}

void _artistOrderTests() {
  group("one artist's", () {
    test('albums run from the oldest year, unknown years and then the single '
        'groupings last', () async {
      await _seedArtistOrder();
      final albums = await _repo.watchAlbums(artistId: 1).first;
      expect(albums.map((album) => album.id), [2, 6, 5, 3, 7, 4, 8]);
    });

    test('tracks by album are what playing the artist plays', () async {
      await _seedArtistOrder();
      final expected = _letters('jihgfedcba');

      final query = ListQuery(
        kind: MediaKind.tracks,
        artistId: 1,
        sort: LibrarySort.album,
      );
      await _expectList(query, expected);
      expect(await _rows(query, limit: 3, offset: 2), ['h', 'g', 'f']);
      final played = await _repo.getTracksForScope(
        const ArtistScope(artistId: 1),
        offline: false,
      );
      expect(played.map((track) => track.uuidId), expected);
    });
  });
}

void _searchTests() {
  test('a library list has every match of a search, whatever the '
      'accents', () async {
    for (final (id, name) in [(1, 'Émile C'), (2, 'emile b'), (3, 'Emilé A')]) {
      await _seed.artist(id, name);
      await _seed.album(id * 10, artistId: id, name: name);
      await _seed.album(id * 100, artistId: id, single: true);
      await _seed.track('lp$id', artistId: id, albumId: id * 10);
      await _seed.track('one$id', artistId: id, albumId: id * 100, title: name);
    }
    await _db.rebuildFtsIndexes();

    final capped = await _repo.search('emile', limitPerType: 2);
    expect(capped.tracks, hasLength(2));
    for (final text in ['emile', 'ÉMILE']) {
      for (final (kind, expected) in <(MediaKind, List<Object>)>[
        (MediaKind.artists, [2, 3, 1]),
        (MediaKind.albums, [20, 30, 10]),
        (MediaKind.singles, ['one2', 'one3', 'one1']),
        (MediaKind.tracks, ['one2', 'one3', 'one1']),
      ]) {
        await _expectList(ListQuery(kind: kind, searchText: text), expected);
      }
    }
  });
}

/// Names of one, two and more words: the fewer, the better the match.
Future<void> _seedMatches() async {
  for (final (id, name) in [
    (1, 'Echo and the Long Winded Players'),
    (2, 'Echo'),
    (3, 'Echo Two'),
    (4, 'Echo One'),
    (5, 'Silent'),
  ]) {
    await _seed.artist(id, name);
    await _seed.album(id * 100, artistId: id, single: true);
  }
  for (final (uuid, artist, title) in [
    ('a', 1, 'Echo of a long and winding road'),
    ('z', 2, 'Echo'),
    ('m', 3, 'Echo'),
    ('b', 4, 'Echo Park'),
    ('q', 5, 'Quiet'),
  ]) {
    await _seed.track(
      uuid,
      artistId: artist,
      albumId: artist * 100,
      title: title,
    );
  }
  for (final (id, name, title) in [
    (10, 'Echo in a Long Name', 'Echo Park Live Take'),
    (20, 'Echo', 'Other'),
    (30, 'Echo Two', 'Other'),
    (31, 'Echo One', 'Other'),
  ]) {
    await _seed.album(id, artistId: 5, name: name);
    await _seed.track('lp$id', artistId: 5, albumId: id, title: title);
  }
  await _db.rebuildFtsIndexes();
}

void _bestMatchTests() {
  group('library list by best match', () {
    const expected = <MediaKind, List<Object>>{
      MediaKind.artists: [2, 3, 4, 1],
      MediaKind.albums: [20, 30, 31, 10],
      MediaKind.singles: ['z', 'm', 'b', 'a'],
      MediaKind.tracks: ['z', 'm', 'b', 'lp10', 'a'],
    };

    test('runs from the best match, equal ones as they were stored, in pages '
        'too', () async {
      await _seedMatches();

      for (final MapEntry(key: kind, value: rows) in expected.entries) {
        final query = ListQuery(
          kind: kind,
          sort: LibrarySort.bestMatch,
          searchText: 'echo',
        );
        await _expectList(query, rows);
        expect(
          [
            for (var offset = 0; offset < 6; offset += 2)
              ...await _rows(query, limit: 2, offset: offset),
          ],
          rows,
          reason: '${kind.name}, pages',
        );
      }
    });

    test('is the order of the library search', () async {
      await _seedMatches();
      final found = await _repo.search('echo', limitPerType: 20);
      Future<List<Object>> best(MediaKind kind) => _rows(
        ListQuery(kind: kind, sort: LibrarySort.bestMatch, searchText: 'echo'),
      );

      expect(await best(MediaKind.artists), found.artists.map((a) => a.id));
      expect(await best(MediaKind.albums), [
        for (final album in found.albums)
          if (!album.isSingleGrouping) album.id,
      ]);
      expect(await best(MediaKind.tracks), found.tracks.map((t) => t.uuidId));
    });
  });
}

void _liveCountTests() {
  group('library list count', () {
    /// An artist with one album track and one single.
    Future<void> addArtist(int id) => _db.transaction(() async {
      await _seed.artist(id, 'Artist $id');
      await _seed.album(id * 10, artistId: id, name: 'Album');
      await _seed.album(id * 100, artistId: id, single: true);
      await _seed.track('lp$id', artistId: id, albumId: id * 10);
      await _seed.track('one$id', artistId: id, albumId: id * 100);
    });

    for (final (kind, one, two) in [
      (MediaKind.artists, 1, 2),
      (MediaKind.albums, 1, 2),
      (MediaKind.singles, 1, 2),
      (MediaKind.tracks, 2, 4),
    ]) {
      test('of ${kind.name} follows added and deleted tracks', () async {
        await addArtist(1);
        final counts = _listen(_repo.watchCount(ListQuery(kind: kind)));
        expect(await _next(counts), one);

        await addArtist(2);
        expect(await _next(counts), two);

        await _db.transaction(() async {
          await (_db.delete(
            _db.trackmetadata,
          )..where((t) => t.artistId.equals(1))).go();
          await (_db.delete(
            _db.tracks,
          )..where((t) => t.uuidId.isIn(['lp1', 'one1']))).go();
        });
        expect(await _next(counts), one);
      });
    }
  });
}

/// Artists 1 to 3, each with one album and its one track.
Future<void> _seedThree({bool downloaded = false}) async {
  for (final (id, uuid) in [(1, 'a'), (2, 'b'), (3, 'c')]) {
    await _seed.artist(id, 'Artist $id');
    await _seed.album(id * 10, artistId: id, name: 'Album $id');
    await _seed.track(
      uuid,
      artistId: id,
      albumId: id * 10,
      createdAt: id,
      downloaded: downloaded && id != 2,
    );
  }
}

void _livePlayTests() {
  group('library list by recently played', () {
    for (final (kind, before, after)
        in <(MediaKind, List<Object>, List<Object>)>[
          (MediaKind.artists, [2, 1, 3], [3, 2, 1]),
          (MediaKind.albums, [20, 10, 30], [30, 20, 10]),
          (MediaKind.tracks, ['b', 'a', 'c'], ['c', 'b', 'a']),
        ]) {
      test('moves ${kind.name} up on a listen, not on a tap', () async {
        await _seedThree();
        await _seed.click('track', 'b', at: 10, kind: 'play');
        final lists = _listen(
          _watch(ListQuery(kind: kind, sort: LibrarySort.recentlyPlayed)),
        );
        expect(await _next(lists), before);

        await _seed.click('album', '30', at: 20);
        expect(await _next(lists), before);

        await _seed.click('track', 'c', at: 30, kind: 'play');
        expect(await _next(lists), after);
      });
    }
  });
}

void _liveDownloadTests() {
  group('downloaded recently added', () {
    for (final (kind, before, after) in [
      (
        MediaKind.artists,
        ['artist:3', 'artist:1'],
        ['artist:3', 'artist:2', 'artist:1'],
      ),
      (
        MediaKind.albums,
        ['album:30', 'album:10'],
        ['album:30', 'album:20', 'album:10'],
      ),
      (MediaKind.tracks, ['c', 'a'], ['c', 'b', 'a']),
    ]) {
      test('${kind.name} gain a row when a download finishes', () async {
        await _seedThree(downloaded: true);
        final query = ListQuery(
          kind: kind,
          sort: LibrarySort.dateAdded,
          filter: LibraryFilter.downloaded,
        );
        final lists = _listen(
          _repo
              .watchRecentlyAdded(query)
              .map((rows) => rows.map(recentlyAddedKey).toList()),
        );
        final counts = _listen(_repo.watchCount(query));
        expect(await _next(lists), before);
        expect(await _next(counts), before.length);

        await markDownloaded(_db, 'b');
        expect(await _next(lists), after);
        expect(await _next(counts), after.length);
      });
    }
  });
}
