import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/collection_ordering.dart';
import 'package:frontend/repositories/queue_repository.dart';

import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';
import 'recently_added_keys.dart';

late AppDatabase _db;
late BrowseRepository _repo;
late CatalogSeed _seed;

/// How artist and album names order the library's lists. Expected orders are
/// written out by hand. [CatalogSeed] adds every track at the same time.
void main() {
  setUp(() {
    _db = testDatabase();
    _repo = BrowseRepository(_db);
    _seed = CatalogSeed(_db);
  });

  _nameTests();
  _listTests();
  _libraryTracksTests();
  _tieTests();
  _equalNamedArtistsTests();
  _oneLeadingTheTests();
}

Future<List<String>> _libraryTracks() async => [
  for (final track in await _repo.watchTracks().first) track.uuidId,
];

/// The queue a tap on [uuid] in the whole library's list builds.
Future<List<String>> _queueOfTap(String uuid) async {
  await seedTestBinding(_db);
  final queue = QueueRepository(_db);
  final session = await queue.createSessionFromQuery(
    sourceType: 'library',
    currentUuid: uuid,
    orderBy: CollectionOrdering.tracksFor(null),
  );
  return [
    for (final entry in await queue.getPlaybackEntries(session)) entry.uuidId,
  ];
}

void _nameTests() {
  test('a name is ordered without its leading "The ", in any case', () async {
    for (final (id, name) in [
      (1, null),
      (2, 'Theory'),
      (3, 'Thebes'),
      (4, 'The The'),
      (5, 'The'),
      (6, 'The '),
      (7, 'Into The Blue'),
      (8, 'Cher'),
      (9, 'Bandit'),
      (10, 'The Band'),
      (11, 'the band'),
      (12, 'THE BAND'),
      (13, 'bach'),
    ]) {
      await _seed.artist(id, 'Owner $id');
      await _seed.album(id, artistId: id, name: name);
    }

    final rows = await _db
        .watchAlbums(orderBy: CollectionOrdering.albumsByTitle)
        .first;

    expect(rows.map((row) => row.readNullable<String>('name')), [
      'bach',
      'The Band',
      'the band',
      'THE BAND',
      'Bandit',
      'Cher',
      'Into The Blue',
      'The The',
      'The',
      'The ',
      'Thebes',
      'Theory',
      null,
    ]);
  });
}

/// Three artists, each with an album and a single. The ids, album names and
/// titles all run against the artists' names.
Future<void> _seedArtists() async {
  for (final (id, name, album) in [
    (1, 'Cher', 'Alpha'),
    (2, 'The Band', 'Mike'),
    (3, 'Ace', 'Zulu'),
  ]) {
    await _seed.artist(id, name);
    await _seed.album(id * 10, artistId: id, name: album);
    await _seed.album(id * 100, artistId: id, single: true);
    await _seed.track(
      'lp$id',
      artistId: id,
      albumId: id * 10,
      artistName: name,
    );
    await _seed.track(
      'one$id',
      artistId: id,
      albumId: id * 100,
      artistName: name,
    );
  }
}

/// One artist's albums, whose ids run against their names.
Future<void> _seedAlbums() async {
  await _seed.artist(1, 'Owner');
  for (final (id, name) in [(10, 'Cher'), (20, 'The Band'), (30, 'Ace')]) {
    await _seed.album(id, artistId: 1, name: name);
    await _seed.track('t$id', artistId: 1, albumId: id);
  }
}

void _listTests() {
  group('a leading "The" does not count in', () {
    test('the artist list', () async {
      await _seedArtists();
      await _seed.artist(4, 'Band');
      final artists = await _repo.watchArtists().first;
      expect(artists.map((a) => a.id), [3, 2, 4, 1]);
    });

    test('albums by artist', () async {
      await _seedArtists();
      final albums = await _repo.watchAlbums().first;
      expect(
        [
          for (final album in albums)
            if (!album.isSingleGrouping) album.id,
        ],
        [30, 20, 10],
      );
    });

    test("an artist's albums by name", () async {
      await _seedAlbums();
      final albums = await _repo.watchAlbums(artistId: 1).first;
      expect(albums.map((a) => a.id), [30, 20, 10]);
    });

    test('singles by artist', () async {
      await _seedArtists();
      final singles = await _repo
          .watchTrackRows(
            ListQuery(kind: MediaKind.singles, sort: LibrarySort.artist),
          )
          .first;
      expect(singles.map((t) => t.uuidId), ['one3', 'one2', 'one1']);
    });

    test('recently added artists of one time', () async {
      await _seedArtists();
      expect(
        await recentlyAddedKeys(
          _repo,
          MediaKind.artists,
          sort: LibrarySort.title,
        ),
        ['artist:3', 'artist:2', 'artist:1'],
      );
    });

    test('recently added albums of one time, by artist', () async {
      await _seedArtists();
      expect(
        await recentlyAddedKeys(
          _repo,
          MediaKind.albums,
          sort: LibrarySort.artist,
        ),
        ['album:30', 'album:20', 'album:10'],
      );
    });

    test('recently added albums of one time, by name', () async {
      await _seedAlbums();
      expect(
        await recentlyAddedKeys(
          _repo,
          MediaKind.albums,
          sort: LibrarySort.title,
        ),
        ['album:30', 'album:20', 'album:10'],
      );
    });

    test('tracks by album artist', () async {
      for (final (uuid, name) in [
        ('a', 'Cher'),
        ('b', 'The Band'),
        ('c', 'Ace'),
      ]) {
        await _seed.track(uuid);
        await (_db.update(_db.trackmetadata)
              ..where((t) => t.uuidId.equals(uuid)))
            .write(TrackmetadataCompanion(albumArtist: Value(name)));
      }

      final rows = await _db
          .watchTracks(orderBy: [OrderParameter(column: 'album_artist')])
          .first;
      expect(rows.map((row) => row.read<String>('uuid_id')), ['c', 'b', 'a']);
    });

    test('tracks by artist, while it counts in a title', () async {
      for (final (uuid, artist, title) in [
        ('a', 'Band', 'Zoo'),
        ('b', 'The Band', 'The End'),
        ('c', 'Band', 'Sun'),
        ('d', 'The Band', 'Echo'),
        ('e', 'Ace', 'Zulu'),
      ]) {
        await _seed.track(uuid, artistName: artist, title: title);
      }

      expect(
        await recentlyAddedKeys(
          _repo,
          MediaKind.tracks,
          sort: LibrarySort.artist,
        ),
        ['e', 'd', 'c', 'b', 'a'],
      );
    });
  });
}

/// Tracks that differ in one of artist and album; null is unknown.
Future<void> _seedLibraryTracks(
  List<(String uuid, String? artist, String? album)> tracks,
) async {
  for (final (uuid, artist, album) in tracks) {
    await _seed.track(uuid);
    await (_db.update(
      _db.trackmetadata,
    )..where((t) => t.uuidId.equals(uuid))).write(
      TrackmetadataCompanion(artist: Value(artist), album: Value(album)),
    );
  }
}

const _tracksOfFiveArtists = [
  ('a', null, 'X'),
  ('b', 'Dido', 'X'),
  ('c', 'The Cure', 'X'),
  ('d', 'bea', 'X'),
  ('e', 'Ace', 'X'),
];

void _libraryTracksTests() {
  group('the whole library ignores case and a leading "The", unknown last', () {
    test('by artist', () async {
      await _seedLibraryTracks(_tracksOfFiveArtists);
      expect(await _libraryTracks(), ['e', 'd', 'c', 'b', 'a']);
    });

    test('by album within an artist', () async {
      await _seedLibraryTracks([
        ('a', 'Ace', null),
        ('b', 'Ace', 'Delta'),
        ('c', 'Ace', 'The Cellar'),
        ('d', 'Ace', 'beta'),
        ('e', 'Ace', 'Alpha'),
      ]);
      expect(await _libraryTracks(), ['e', 'd', 'c', 'b', 'a']);
    });

    test('in the queue a tap builds', () async {
      await _seedLibraryTracks(_tracksOfFiveArtists);
      expect(await _queueOfTap('c'), ['e', 'd', 'c', 'b', 'a']);
    });
  });
}

/// "The Band" (artist 1, tracks `the-…`) and "Band" (artist 2, tracks
/// `band-…`), each with an album "Live" and a self-titled one of two tracks.
Future<void> _seedEqualNamedAlbums() async {
  for (final (id, name, prefix) in [
    (1, 'The Band', 'the'),
    (2, 'Band', 'band'),
  ]) {
    await _seed.artist(id, name);
    for (final (albumId, album, key) in [
      (id * 10, 'Live', 'live'),
      (id * 10 + 1, name, 'self'),
    ]) {
      await _seed.album(albumId, artistId: id, name: album);
      for (final number in [1, 2]) {
        await _seed.track(
          '$prefix-$key-$number',
          artistId: id,
          albumId: albumId,
          artistName: name,
          albumName: album,
          trackNumber: number,
        );
      }
    }
  }
}

const _equalNamedAlbumsInOrder = [
  'the-self-1',
  'the-self-2',
  'the-live-1',
  'the-live-2',
  'band-self-1',
  'band-self-2',
  'band-live-1',
  'band-live-2',
];

void _tieTests() {
  group('"The Band" and "Band"', () {
    for (final (kind, sort, first, second) in [
      (MediaKind.artists, LibrarySort.title, 'artist:1', 'artist:2'),
      (MediaKind.albums, LibrarySort.title, 'album:10', 'album:20'),
      (MediaKind.tracks, LibrarySort.artist, 'a', 'b'),
    ]) {
      test('${kind.name}: pages of one row follow the id', () async {
        for (final (id, name, uuid) in [
          (2, 'Band', 'b'),
          (1, 'The Band', 'a'),
        ]) {
          await _seed.artist(id, name);
          await _seed.album(id * 10, artistId: id, name: name);
          await _seed.track(
            uuid,
            artistId: id,
            albumId: id * 10,
            artistName: name,
            title: 'Same',
          );
        }

        expect(await recentlyAddedKeys(_repo, kind, sort: sort, limit: 1), [
          first,
        ]);
        expect(
          await recentlyAddedKeys(_repo, kind, sort: sort, limit: 1, offset: 1),
          [second],
        );
        expect(
          await recentlyAddedKeys(_repo, kind, sort: sort, limit: 1, offset: 2),
          isEmpty,
        );
      });
    }

    test('keep their albums apart in the list of every album', () async {
      await _seed.artist(1, 'The Band');
      await _seed.artist(2, 'Band');
      for (final (id, artistId, year) in [
        (10, 1, 2001),
        (11, 1, 2020),
        (20, 2, 2010),
        (21, 2, 1990),
      ]) {
        await _seed.album(id, artistId: artistId, year: year, name: '$id');
      }

      final albums = await _repo.watchAlbums().first;
      expect(albums.map((a) => a.id), [10, 11, 21, 20]);
    });

    test('keep the tracks of equal-named albums apart in the whole '
        'library', () async {
      await _seedEqualNamedAlbums();
      expect(await _libraryTracks(), _equalNamedAlbumsInOrder);
    });

    test('keep the tracks of equal-named albums apart in the queue a tap '
        'builds', () async {
      await _seedEqualNamedAlbums();
      expect(await _queueOfTap('band-live-1'), _equalNamedAlbumsInOrder);
    });
  });
}

void _equalNamedArtistsTests() {
  test('the tracks of "The Band" and "Band" do not alternate in the list by '
      'artist, nor in the queue it plays', () async {
    // The titles alternate between the two, and the uuids run against them.
    for (final (uuid, artistId, name, title) in [
      ('d', 1, 'The Band', 'Ask'),
      ('c', 2, 'Band', 'Bye'),
      ('b', 1, 'The Band', 'Cry'),
      ('a', 2, 'Band', 'Dot'),
      ('e', 3, 'Cher', 'Aria'),
    ]) {
      await _seed.track(
        uuid,
        artistId: artistId,
        artistName: name,
        title: title,
      );
    }
    final byArtist = ListQuery(
      kind: MediaKind.tracks,
      sort: LibrarySort.artist,
    );

    final rows = await _repo.watchTrackRows(byArtist).first;
    expect(rows.map((track) => track.uuidId), ['d', 'b', 'c', 'a', 'e']);
    expect(await _repo.getListTrackUuids(byArtist), ['d', 'b', 'c', 'a', 'e']);
  });
}

/// "The Wall" (album 10) and "Wall" (album 20) of one artist. The uuids run
/// against the order of the tracks. On "The Wall" track `e` has no number, and
/// track `a` names a guest as its artist. The singles `h` and `g` have no
/// album, and the ids of their groupings run against their numbers.
Future<void> _seedWalls() async {
  await _seed.artist(1, 'Ace');
  for (final (id, name) in [(20, 'Wall'), (10, 'The Wall')]) {
    await _seed.album(id, artistId: 1, name: name);
  }
  for (final (id, year) in [(30, 2001), (40, 2002)]) {
    await _seed.album(id, artistId: 1, year: year, single: true);
  }
  for (final (uuid, albumId, album, number, artist) in [
    ('f', 20, 'Wall', 1, 'Ace'),
    ('b', 20, 'Wall', 2, 'Ace'),
    ('e', 10, 'The Wall', null, 'Ace'),
    ('d', 10, 'The Wall', 1, 'Ace'),
    ('c', 10, 'The Wall', 2, 'Ace'),
    ('a', 10, 'The Wall', 3, 'Ace feat. Bea'),
    ('h', 40, null, 1, 'Ace'),
    ('g', 30, null, 2, 'Ace'),
  ]) {
    await _seed.track(
      uuid,
      artistId: 1,
      albumId: albumId,
      artistName: artist,
      albumName: album,
      trackNumber: number ?? 1,
      unknown: {if (number == null) 'track_number', if (album == null) 'album'},
    );
  }
}

const _wallsInOrder = ['e', 'd', 'c', 'f', 'b', 'h', 'g', 'a'];

void _oneLeadingTheTests() {
  group('names that differ by a leading "The" alone', () {
    test("keep each album's tracks together in the whole library, one "
        'without a number first and one of a guest with the guest', () async {
      await _seedWalls();
      expect(await _libraryTracks(), _wallsInOrder);
    });

    test("keep each album's tracks together in the queue a tap "
        'builds', () async {
      await _seedWalls();
      expect(await _queueOfTap('f'), _wallsInOrder);
    });

    test("keep each artist's albums together in the album list by "
        'artist', () async {
      await _seed.artist(1, 'The Band');
      await _seed.artist(2, 'Band');
      for (final (artistId, id, album) in [
        (1, 11, 'Cahoots'),
        (2, 20, 'Demo'),
        (1, 10, 'Stage Fright'),
      ]) {
        await _seed.album(id, artistId: artistId, name: album);
        await _seed.track('t$id', artistId: artistId, albumId: id);
      }

      final albums = await _repo
          .watchAlbumRows(
            ListQuery(kind: MediaKind.albums, sort: LibrarySort.artist),
          )
          .first;
      expect(albums.map((a) => a.id), [11, 10, 20]);
    });
  });
}
