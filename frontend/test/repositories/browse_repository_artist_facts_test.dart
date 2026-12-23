import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/library_seed.dart' show markDownloaded;
import '../helpers/query_probes.dart';
import '../helpers/sync_tombstone.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';

late SelectRecorder _selects;
late AppDatabase _db;
late BrowseRepository _repo;
late CatalogSeed _seed;

void main() {
  setUp(() {
    _selects = SelectRecorder(capture: true);
    _db = testDatabase(interceptor: _selects);
    _repo = BrowseRepository(_db);
    _seed = CatalogSeed(_db);
  });

  _numberTests();
  _lengthTests();
  _coverTests();
  _askedTests();
  _liveTests();
  _valueTests();
}

Future<Map<int, ArtistFacts>> _facts(
  Iterable<int> ids, {
  bool downloadedOnly = false,
}) => _repo.watchArtistFacts(ids, downloadedOnly: downloadedOnly).first;

typedef _Numbers = ({int albums, int singles, int tracks});

_Numbers _numbersOf(ArtistFacts facts) => (
  albums: facts.albumCount,
  singles: facts.singleCount,
  tracks: facts.trackCount,
);

/// Artist 3 has named albums, one of them only with a track of a guest, one
/// without a track, and single groupings of two years; also a track on the
/// guest's album and one on no album. Artist 2 has only singles, artist 1 is
/// the guest, and artist 4 has nothing. The downloads are fewer in each kind,
/// and one of them is damaged.
Future<void> _seedNumbers() async {
  for (final (id, name) in [(4, 'Abe'), (3, 'Bea'), (2, 'Cy'), (1, 'Dot')]) {
    await _seed.artist(id, name);
  }
  for (final (id, artist, name) in [
    (39, 3, 'Air'),
    (38, 3, 'Earth'),
    (37, 3, 'Only a guest'),
    (36, 3, 'No track'),
    (19, 1, 'Of the guest'),
  ]) {
    await _seed.album(id, artistId: artist, name: name);
  }
  for (final (id, artist, year) in [
    (35, 3, 2001),
    (34, 3, null),
    (29, 2, 1999),
  ]) {
    await _seed.album(id, artistId: artist, year: year, single: true);
  }
  for (final (uuid, artist, album, downloaded, damaged) in [
    ('a', 3, 39, true, false),
    ('b', 3, 39, true, false),
    ('c', 3, 38, true, true),
    ('d', 1, 37, true, false),
    ('e', 3, 35, true, false),
    ('f', 3, 35, false, false),
    ('g', 3, 34, false, false),
    ('h', 3, 19, false, false),
    ('i', 3, null, true, false),
    ('j', 2, 29, true, false),
    ('k', 2, 29, false, false),
  ]) {
    await _seed.track(
      uuid,
      artistId: artist,
      albumId: album,
      downloaded: downloaded,
      damaged: damaged,
    );
  }
}

void _numberTests() {
  group('artist facts', () {
    for (final (filter, expected) in <(LibraryFilter, Map<int, _Numbers>)>[
      (
        LibraryFilter.all,
        {
          1: (albums: 1, singles: 0, tracks: 1),
          2: (albums: 0, singles: 2, tracks: 2),
          3: (albums: 3, singles: 3, tracks: 8),
          4: (albums: 0, singles: 0, tracks: 0),
        },
      ),
      (
        LibraryFilter.downloaded,
        {
          1: (albums: 0, singles: 0, tracks: 1),
          2: (albums: 0, singles: 1, tracks: 1),
          3: (albums: 2, singles: 1, tracks: 4),
          4: (albums: 0, singles: 0, tracks: 0),
        },
      ),
    ]) {
      test('have the numbers of the lists of each artist, filter '
          '${filter.name}', () async {
        await _seedNumbers();

        final facts = await _facts([
          4,
          2,
          3,
          1,
        ], downloadedOnly: filter == LibraryFilter.downloaded);

        expect(facts.map((id, f) => MapEntry(id, _numbersOf(f))), expected);
        Future<int> count(MediaKind kind, int id) => _repo
            .watchCount(ListQuery(kind: kind, artistId: id, filter: filter))
            .first;
        for (final MapEntry(key: id, value: numbers) in expected.entries) {
          expect(
            (
              albums: await count(MediaKind.albums, id),
              singles: await count(MediaKind.singles, id),
              tracks: await count(MediaKind.tracks, id),
            ),
            numbers,
            reason: 'lists of artist $id',
          );
        }
      });
    }
  });
}

void _lengthTests() {
  group('artist length', () {
    test('is that of all tracks, and null for the one artist with a track of '
        'unknown length', () async {
      await _seed.artist(2, 'Ann');
      await _seed.artist(1, 'Bob');
      await _seed.album(20, artistId: 2, name: 'Air');
      await _seed.track('a', artistId: 2, albumId: 20, duration: 60.5);
      await _seed.track('b', artistId: 2, duration: 200.25);
      await _seed.track('c', artistId: 1, duration: 30, downloaded: true);
      await _seed.track('d', artistId: 1, duration: null);

      final all = await _facts([1, 2]);
      final downloaded = await _facts([1, 2], downloadedOnly: true);

      expect(all[2]!.duration, 260.75);
      expect(all[1]!.duration, isNull);
      expect(all[1]!.trackCount, 2);
      expect(downloaded[1]!.duration, 30);
      expect(downloaded[2]!.duration, 0, reason: 'no track has no length');
    });
  });
}

/// An album of artist 1 with one track; its cover is its id plus 1000.
Future<void> _coveredAlbum(
  int id, {
  int? year,
  String? name,
  bool cover = true,
  bool downloaded = true,
}) async {
  await _seed.album(id, artistId: 1, name: name ?? 'Album $id', year: year);
  await _seed.track(
    'on-$id',
    artistId: 1,
    albumId: id,
    trackNumber: 2,
    art: cover ? id + 1000 : null,
    downloaded: downloaded,
  );
}

void _coverTests() {
  group('artist covers', () {
    setUp(() => _seed.artist(1, 'Ann'));

    test('are those of the first six albums: by year with the unknown last, '
        'then name, then id', () async {
      await _coveredAlbum(11);
      await _coveredAlbum(12, year: 2020);
      await _coveredAlbum(14, year: 2005, name: 'Same');
      await _coveredAlbum(13, year: 2005, name: 'The Same');
      await _coveredAlbum(15, year: 2005, name: 'alike');
      await _coveredAlbum(16, year: 1970);
      expect((await _facts([1]))[1]!.coverArtIds, [
        1016,
        1015,
        1013,
        1014,
        1012,
        1011,
      ]);

      await _coveredAlbum(17, year: 1960);
      final facts = (await _facts([1]))[1]!;

      expect(facts.coverArtIds, [1017, 1016, 1015, 1013, 1014, 1012]);
      expect(facts.albumCount, 7);
    });

    test('leave out an album without a cover, and the single '
        'groupings', () async {
      for (final (id, year) in [
        (17, 2001),
        (16, 2002),
        (15, 2003),
        (14, 2004),
        (13, 2005),
        (12, 2006),
        (11, 2007),
      ]) {
        await _coveredAlbum(id, year: year, cover: id != 16);
      }
      await _seed.album(10, artistId: 1, year: 1950, single: true);
      await _seed.track('single', artistId: 1, albumId: 10, art: 1010);

      final facts = (await _facts([1]))[1]!;

      expect(facts.coverArtIds, [1017, 1015, 1014, 1013, 1012]);
      expect(facts.albumCount, 7);
      expect(facts.singleCount, 1);
    });

    test('are with the filter those of downloaded tracks and '
        'albums', () async {
      await _coveredAlbum(13, year: 2001, downloaded: false);
      await _coveredAlbum(12, year: 2002);
      await _coveredAlbum(11, year: 2003);
      await _seed.track('first', artistId: 1, albumId: 12, art: 5);

      final all = await _facts([1]);
      final downloaded = await _facts([1], downloadedOnly: true);

      expect(all[1]!.coverArtIds, [1013, 5, 1011]);
      expect(downloaded[1]!.coverArtIds, [1012, 1011]);
    });
  });
}

void _askedTests() {
  group('artist facts asked for', () {
    test('leave out an id the library does not have, and give an artist once '
        'who is asked for twice', () async {
      await _seedNumbers();

      final facts = await _facts([99, 2, 1, 2]);

      expect(facts.keys, unorderedEquals([1, 2]));
      expect(facts[2]!.trackCount, 2);
      expect(await _facts([]), isEmpty);
    });

    for (final count in [3, 40000]) {
      test('are read for $count artists in one statement with one '
          'variable', () async {
        await _seedNumbers();
        _selects.reset();

        final facts = await _facts([for (var id = 1; id <= count; id++) id]);

        expect(facts[3]!.trackCount, 8);
        expect(_selects.selects, 1);
        expect(_selects.statements.single.args, hasLength(1));
      });
    }
  });
}

/// The facts of artist 1 one subscription gives, one for each call.
Future<ArtistFacts?> Function() _following({required bool downloadedOnly}) {
  final facts = StreamIterator(
    _repo.watchArtistFacts([1], downloadedOnly: downloadedOnly),
  );
  addTearDown(facts.cancel);
  return () async {
    expect(await facts.moveNext(), isTrue);
    return facts.current[1];
  };
}

void _liveTests() {
  group('live artist facts', () {
    setUp(() async {
      await _seed.artist(1, 'Ann');
      await _coveredAlbum(12, year: 2001, downloaded: false);
      await _coveredAlbum(11, year: 2002, downloaded: false);
    });

    test('follow a new track, edits and the last track leaving', () async {
      final next = _following(downloadedOnly: false);
      expect((await next())!.duration, 360);

      await _db.transaction(
        () => _seed.track('new', artistId: 1, albumId: 11, duration: 40),
      );
      final grown = (await next())!;
      expect(grown.trackCount, 3);
      expect(grown.duration, 400);

      await (_db.update(_db.trackmetadata)
            ..where((t) => t.uuidId.equals('new')))
          .write(const TrackmetadataCompanion(duration: Value(null)));
      expect((await next())!.duration, isNull);

      await (_db.update(_db.albums)..where((a) => a.id.equals(12))).write(
        const AlbumsCompanion(year: Value(2003)),
      );
      expect((await next())!.coverArtIds, [1011, 1012]);

      await applySyncTombstone(_db, ['new', 'on-11', 'on-12']);
      expect(await next(), isNull);
    });

    test('follow with the filter a finished download', () async {
      final next = _following(downloadedOnly: true);
      final before = (await next())!;
      expect(_numbersOf(before), (albums: 0, singles: 0, tracks: 0));
      expect(before.coverArtIds, isEmpty);

      await markDownloaded(_db, 'on-11');

      final after = (await next())!;
      expect(_numbersOf(after), (albums: 1, singles: 0, tracks: 1));
      expect(after.duration, 180);
      expect(after.coverArtIds, [1011]);
    });
  });
}

void _valueTests() {
  test('artist facts are equal only when every fact is', () {
    ArtistFacts facts({
      int albums = 1,
      int singles = 2,
      int tracks = 3,
      double? duration = 4,
      List<int> covers = const [5, 6],
    }) => ArtistFacts(
      albumCount: albums,
      singleCount: singles,
      trackCount: tracks,
      duration: duration,
      coverArtIds: covers,
    );

    expect(facts(), facts());
    for (final other in [
      facts(albums: 9),
      facts(singles: 9),
      facts(tracks: 9),
      facts(duration: null),
      facts(covers: [6, 5]),
    ]) {
      expect(facts(), isNot(other));
    }
  });
}
