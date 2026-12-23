import 'dart:async';

import 'package:drift/drift.dart' show InsertMode, Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/test_database.dart';

late AppDatabase _db;
late BrowseRepository _repo;

void main() {
  setUp(() {
    _db = testDatabase();
    _repo = BrowseRepository(_db);
  });

  _groupingRuleTests();
  _artistTests();
  _queryTests();
  _sortTests();
  _pageTests();
  _liveTests();
}

/// Adds one searchable track and whatever it belongs to. Without [albumId] it
/// goes into the artist's grouping of tracks with no album for that [year].
Future<void> _add(
  String uuid, {
  int artistId = 1,
  String? title,
  String? artist,
  int? year,
  int createdAt = 0,
  int? albumId,
  String? albumName,
  String? trackAlbum,
  bool? grouping,
}) async {
  final album = albumId ?? artistId * 10000 + (year ?? 0);
  await _db
      .into(_db.artists)
      .insert(
        ArtistsCompanion(id: Value(artistId), name: Value('Owner $artistId')),
        mode: InsertMode.insertOrIgnore,
      );
  await _db
      .into(_db.albums)
      .insert(
        AlbumsCompanion(
          id: Value(album),
          name: Value(albumName),
          artistId: Value(artistId),
          year: Value(year),
          isSingleGrouping: Value(grouping ?? albumId == null),
        ),
        mode: InsertMode.insertOrIgnore,
      );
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
          album: Value(trackAlbum ?? albumName),
          artistId: Value(artistId),
          albumId: Value(album),
          year: Value(year),
        ),
      );
  await _db.applyTrackFtsDelta(uuid, null);
}

final _allSingles = ListQuery(kind: MediaKind.singles);

Future<List<String>> _singles({
  int? artistId,
  String query = '',
  LibrarySort sort = LibrarySort.title,
  int? limit,
  int offset = 0,
}) async {
  final rows = await _repo
      .watchTrackRows(
        ListQuery(
          kind: MediaKind.singles,
          artistId: artistId,
          sort: sort,
          searchText: query,
        ),
        limit: limit,
        offset: offset,
      )
      .first;
  return [for (final track in rows) track.uuidId];
}

void _groupingRuleTests() {
  group('singles grouping rule', () {
    test('lists each track of a grouping with no album and no track of a '
        'named album', () async {
      await _add('loose1', title: 'A', year: 2020);
      await _add('loose2', title: 'B', year: 2020);
      await _add('only', title: 'C', albumId: 5, albumName: 'One Song');
      await _add('lp1', title: 'D', albumId: 6, albumName: 'Long Play');
      await _add('lp2', title: 'E', albumId: 6, albumName: 'Long Play');

      final rows = await _repo.watchTrackRows(_allSingles).first;

      expect(rows.map((t) => t.uuidId), ['loose1', 'loose2']);
      expect(rows.first.title, 'A');
      expect(rows.first.artistId, 1);
      expect(rows.first.albumId, 12020);
      expect(rows.first.year, 2020);
      expect(rows.first.duration, isNull);
    });

    test('membership follows the flag AlbumUI carries, not the album text of '
        'the track', () async {
      await _add('flagged', title: 'A', year: 2001, trackAlbum: 'Leftover');
      await _add('unflagged', title: 'B', albumId: 7, grouping: false);

      final albums = await _repo.watchAlbums().first;
      final groupings = {
        for (final album in albums)
          if (album.isSingleGrouping) album.id,
      };
      final rows = await _repo.watchTrackRows(_allSingles).first;

      expect(rows.map((t) => t.uuidId), ['flagged']);
      expect(rows.map((t) => t.albumId).toSet(), groupings);
    });
  });
}

void _artistTests() {
  group('singles artistId', () {
    test('keeps only that artist, whose singles never mix with another '
        'artist', () async {
      await _add('one-a', title: 'A', year: 2020);
      await _add('two-b', artistId: 2, title: 'B', year: 2020);
      await _add('one-c', title: 'C', year: 2021);
      await _add('two-d', artistId: 2, title: 'D');
      await _add('lp', artistId: 3, albumId: 8, albumName: 'Only Albums');

      expect(await _singles(artistId: 1), ['one-a', 'one-c']);
      expect(await _singles(artistId: 2), ['two-b', 'two-d']);
      expect(await _singles(artistId: 3), isEmpty);
      expect(await _singles(), ['one-a', 'two-b', 'one-c', 'two-d']);
    });
  });
}

void _queryTests() {
  group('singles query', () {
    test('matches a title or an artist from the start of a word, ignoring '
        'case', () async {
      await _add('title', title: 'Harbour Bells', artist: 'Mira');
      await _add('artist', title: 'Moth Waltz', artist: 'The Harbourers');
      await _add('neither', title: 'Late Ferry', artist: 'Mira');
      await _add('unknown');
      await _add(
        'named',
        title: 'Harbour Lights',
        albumId: 9,
        albumName: 'Harbour',
      );

      expect(await _singles(query: 'hARBOUR'), ['title', 'artist']);
      expect(await _singles(query: '  bell '), ['title']);
      expect(await _singles(query: 'mira'), ['title', 'neither']);
      expect(await _singles(query: 'arbour'), isEmpty);
      expect(await _singles(query: 'zzz'), isEmpty);
    });

    test('needs every word, each in the title or the artist', () async {
      await _add('both', title: 'Harbour Bells', artist: 'Mira');
      await _add('one', title: 'Late Ferry', artist: 'Mira');

      expect(await _singles(query: 'mira bells'), ['both']);
      expect(await _singles(query: 'bells zzz'), isEmpty);
    });

    test('ignores accents in the text and in the library', () async {
      await _add('accent', title: 'Halo', artist: 'Beyoncé');
      await _add('capital', title: 'Émile');
      await _add('plain', title: 'Emile again');

      expect(await _singles(query: 'beyonce'), ['accent']);
      expect(await _singles(query: 'émile'), ['plain', 'capital']);
      expect(await _singles(query: 'emile'), ['plain', 'capital']);
    });

    test('a blank query keeps every single', () async {
      await _add('known', title: 'A', artist: 'B');
      await _add('unknown');

      for (final query in ['', '   ']) {
        expect(await _singles(query: query), [
          'known',
          'unknown',
        ], reason: '"$query"');
      }
    });

    test('takes quotes and search operators as typed text', () async {
      await _add('and', title: 'Salt and Sand');
      await _add('quote', title: "Sailor's Song");
      await _add('salt', title: 'Salt');

      for (final (query, expected) in [
        ('"salt"', ['salt', 'and']),
        ('"salt', ['salt', 'and']),
        ('salt*', ['salt', 'and']),
        ('-salt', ['salt', 'and']),
        ('salt AND sand', ['and']),
        ('salt OR sailor', <String>[]),
        ('salt NOT sand', <String>[]),
        ('NEAR(salt sand)', <String>[]),
        ('title:salt', <String>[]),
        ("sailor's", ['quote']),
      ]) {
        expect(await _singles(query: query), expected, reason: query);
      }
    });

    test('a text of symbols only finds nothing', () async {
      await _add('percent', title: '100% Wool');
      await _add('under', title: 'snake_case');

      for (final query in ['%', '_', '"', "'", '*', '( )', '-']) {
        expect(await _singles(query: query), isEmpty, reason: query);
      }
    });

    test('finds the tracks the library search finds', () async {
      await _add('a', title: 'Salt and Sand', artist: 'Beyoncé');
      await _add('b', title: "Sailor's Song", artist: 'Sandy');
      await _add('c', title: 'Émile', artist: 'Sal');

      for (final query in ['sa', 'and', 'beyonce', "sailor's", 'l', '%']) {
        final found = await _repo.search(query, types: {SearchType.tracks});
        expect((await _singles(query: query)).toSet(), {
          for (final track in found.tracks) track.uuidId,
        }, reason: query);
      }
    });

    test('narrows within one artist', () async {
      await _add('mine', title: 'Echo');
      await _add('mine-other', title: 'Drift');
      await _add('theirs', artistId: 2, title: 'Echo');

      expect(await _singles(artistId: 1, query: 'echo'), ['mine']);
    });
  });
}

void _sortTests() {
  group('singles sort', () {
    Future<void> seed() async {
      await _add('a', title: 'beta', artist: 'Cy', year: 2022, createdAt: 30);
      await _add('b', title: 'Alpha', artist: 'cy', year: 2024, createdAt: 10);
      await _add('c', title: 'Gamma', artist: 'Bo', year: 2019, createdAt: 40);
      await _add('d', createdAt: 20);
    }

    for (final (sort, expected) in [
      (LibrarySort.title, ['b', 'a', 'c', 'd']),
      (LibrarySort.artist, ['c', 'b', 'a', 'd']),
      (LibrarySort.year, ['c', 'a', 'b', 'd']),
      (LibrarySort.dateAdded, ['c', 'a', 'd', 'b']),
    ]) {
      test('${sort.name} orders the list, unknown values last', () async {
        await seed();

        expect(await _singles(sort: sort), expected);
      });
    }

    test('title is the default order', () async {
      await seed();

      final rows = await _repo.watchTrackRows(_allSingles).first;

      expect(rows.map((t) => t.uuidId), ['b', 'a', 'c', 'd']);
    });

    test('equal keys are ordered by uuid in every sort', () async {
      for (final uuid in ['t3', 't1', 't2']) {
        await _add(uuid, title: 'Same', artist: 'Same', year: 2000);
      }

      for (final sort in [
        LibrarySort.title,
        LibrarySort.artist,
        LibrarySort.year,
        LibrarySort.dateAdded,
        LibrarySort.recentlyPlayed,
      ]) {
        expect(await _singles(sort: sort), [
          't1',
          't2',
          't3',
        ], reason: sort.name);
      }
    });
  });
}

void _pageTests() {
  group('singles page', () {
    Future<void> seed() async {
      for (final (i, uuid) in ['e', 'd', 'c', 'b', 'a'].indexed) {
        await _add(uuid, title: 'Song $uuid', createdAt: i);
      }
    }

    test('limit and offset cut consecutive pages of the sorted list', () async {
      await seed();

      expect(await _singles(limit: 2), ['a', 'b']);
      expect(await _singles(limit: 2, offset: 2), ['c', 'd']);
      expect(await _singles(limit: 2, offset: 4), ['e']);
      expect(await _singles(limit: 2, offset: 5), isEmpty);
      expect(await _singles(sort: LibrarySort.dateAdded, limit: 2, offset: 1), [
        'b',
        'c',
      ]);
    });

    test('without a limit returns every row after the offset', () async {
      await seed();

      expect(await _singles(), ['a', 'b', 'c', 'd', 'e']);
      expect(await _singles(offset: 3), ['d', 'e']);
    });

    test('is cut after the artist and text filters', () async {
      await _add('other', artistId: 2, title: 'Aa match');
      await _add('skipped', title: 'Ab other');
      await _add('first', title: 'Ac match');
      await _add('second', title: 'Ad match');

      expect(await _singles(artistId: 1, query: 'match', limit: 1, offset: 1), [
        'second',
      ]);
    });
  });
}

void _liveTests() {
  group('singles live list', () {
    test('emits again when a track or its grouping changes', () async {
      await _add('a', title: 'Old', year: 2020);
      final lists = StreamIterator(
        _repo
            .watchTrackRows(_allSingles)
            .map((rows) => [for (final track in rows) track.title]),
      );
      addTearDown(lists.cancel);

      expect(await lists.moveNext(), isTrue);
      expect(lists.current, ['Old']);

      await _db
          .update(_db.trackmetadata)
          .write(const TrackmetadataCompanion(title: Value('New')));
      expect(await lists.moveNext(), isTrue);
      expect(lists.current, ['New']);

      await _db
          .update(_db.albums)
          .write(const AlbumsCompanion(isSingleGrouping: Value(false)));
      expect(await lists.moveNext(), isTrue);
      expect(lists.current, isEmpty);

      await _db
          .update(_db.albums)
          .write(const AlbumsCompanion(isSingleGrouping: Value(true)));
      expect(await lists.moveNext(), isTrue);
      expect(lists.current, ['New']);
    });

    test(
      'a searched list emits again when an edit makes a track match',
      () async {
        await _add('a', title: 'Old');
        final lists = StreamIterator(
          _repo
              .watchTrackRows(
                ListQuery(kind: MediaKind.singles, searchText: 'new'),
              )
              .map((rows) => [for (final track in rows) track.title]),
        );
        addTearDown(lists.cancel);

        expect(await lists.moveNext(), isTrue);
        expect(lists.current, isEmpty);

        await _db.applyOptimisticTrackEdit('a', {'title': 'New'});
        expect(await lists.moveNext(), isTrue);
        expect(lists.current, ['New']);
      },
    );
  });
}
