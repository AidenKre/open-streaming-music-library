import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/follow_stream.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';

late AppDatabase _db;
late BrowseRepository _repo;
late CatalogSeed _seed;

/// The filters that find what to download or convert, over a real in-memory
/// database. Expected rows are written out by hand; ids run against the names.
void main() {
  setUp(() {
    _db = testDatabase();
    _repo = BrowseRepository(_db);
    _seed = CatalogSeed(_db);
  });

  _rowTests();
  _liveTests();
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

/// Expects [expected] from the whole list of [query], from its pages of two
/// and from its count.
Future<void> _expectList(ListQuery query, List<Object> expected) async {
  final reason = '"${query.searchText}"';
  expect(await _watch(query).first, expected, reason: reason);
  expect(
    [
      for (var offset = 0; offset <= expected.length; offset += 2)
        ...await _watch(query, limit: 2, offset: offset).first,
    ],
    expected,
    reason: '$reason, pages',
  );
  expect(
    await _repo.watchCount(query).first,
    expected.length,
    reason: '$reason, count',
  );
}

enum _File { none, usable, damaged }

/// Each artist `n` has the album `n0` with the tracks `an` and `bn`, and the
/// single `sn`. Of artist 4 only the single is missing on the device, of
/// artist 2 nothing, and the download of `b3` is damaged.
Future<void> _seedPicks() async {
  for (final (id, name) in [
    (5, 'Abe'),
    (4, 'Night Ape'),
    (3, 'Night Bat'),
    (2, 'Night Cat'),
    (1, 'Night Dog'),
  ]) {
    await _seed.artist(id, name);
    await _seed.album(id * 10, artistId: id, name: '$name LP');
    await _seed.album(id * 100, artistId: id, single: true);
  }
  for (final (uuid, title, codec, file) in [
    ('a5', 'Abe 1', 'flac', _File.none),
    ('b5', 'Abe 2', 'flac', _File.none),
    ('s5', 'Abe 3', 'flac', _File.none),
    ('a4', 'Night Ape 1', 'mp3', _File.usable),
    ('b4', 'Night Ape 2', 'mp3', _File.usable),
    ('s4', 'Night Ape 3', 'flac', _File.none),
    ('a3', 'Night Bat 1', 'flac', _File.usable),
    ('b3', 'Night Bat 2', 'mp3', _File.damaged),
    ('s3', 'Night Bat 3', 'alac', _File.usable),
    ('a2', 'Night Cat 1', 'FLAC', _File.usable),
    ('b2', 'Night Cat 2', 'flac', _File.usable),
    ('s2', 'Night Cat 3', 'flac', _File.usable),
    ('a1', 'Night Dog 1', 'aac', _File.none),
    ('b1', 'Night Dog 2', 'pcm_s16le', _File.usable),
    ('s1', 'Night Dog 3', null, _File.none),
  ]) {
    final artist = int.parse(uuid[1]);
    await _seed.track(
      uuid,
      artistId: artist,
      albumId: uuid.startsWith('s') ? artist * 100 : artist * 10,
      title: title,
      codec: codec,
      downloaded: file == _File.usable,
      damaged: file == _File.damaged,
    );
  }
  await _db.rebuildFtsIndexes();
}

void _rowTests() {
  group('the list of', () {
    for (final (kind, filter, all, found)
        in <(MediaKind, LibraryFilter, List<Object>, List<Object>)>[
          (
            MediaKind.artists,
            LibraryFilter.notOnDevice,
            [5, 4, 3, 1],
            [4, 3, 1],
          ),
          (MediaKind.albums, LibraryFilter.notOnDevice, [50, 30, 10], [30, 10]),
          (
            MediaKind.singles,
            LibraryFilter.notOnDevice,
            ['s5', 's4', 's1'],
            ['s4', 's1'],
          ),
          (
            MediaKind.tracks,
            LibraryFilter.notOnDevice,
            ['a5', 'b5', 's5', 's4', 'b3', 'a1', 's1'],
            ['s4', 'b3', 'a1', 's1'],
          ),
          (MediaKind.artists, LibraryFilter.flacOnly, [5, 4, 3, 2], [4, 3, 2]),
          (MediaKind.albums, LibraryFilter.flacOnly, [50, 30, 20], [30, 20]),
          (
            MediaKind.singles,
            LibraryFilter.flacOnly,
            ['s5', 's4', 's2'],
            ['s4', 's2'],
          ),
          (
            MediaKind.tracks,
            LibraryFilter.flacOnly,
            ['a5', 'b5', 's5', 's4', 'a3', 'a2', 'b2', 's2'],
            ['s4', 'a3', 'a2', 'b2', 's2'],
          ),
        ]) {
      test('${kind.name}, filter ${filter.name}, has its rows with and without '
          'a search, in pages too', () async {
        await _seedPicks();

        await _expectList(ListQuery(kind: kind, filter: filter), all);
        await _expectList(
          ListQuery(kind: kind, filter: filter, searchText: 'night'),
          found,
        );
      });
    }

    test('artists not on the device keeps one whose only missing track is a '
        'single', () async {
      await _seedPicks();
      final ofArtist4 = [
        for (final kind in MediaKind.values)
          await _watch(
            ListQuery(
              kind: kind,
              artistId: 4,
              filter: LibraryFilter.notOnDevice,
            ),
          ).first,
      ];

      expect(ofArtist4, [
        [4],
        <Object>[],
        ['s4'],
        ['s4'],
      ]);
    });
  });
}

/// Artist 2 has nothing on the device. Of artist 1 the tracks `a` and `s` are
/// missing, and `b` of the album of `a` is there.
Future<void> _seedLive() async {
  await _seed.artist(2, 'Abe');
  await _seed.artist(1, 'Bea');
  await _seed.album(20, artistId: 2, name: 'Abe LP');
  await _seed.album(200, artistId: 2, single: true);
  await _seed.album(10, artistId: 1, name: 'Bea LP');
  await _seed.album(100, artistId: 1, single: true);
  for (final (uuid, artist, album, title) in [
    ('c', 2, 20, 'Abe 1'),
    ('t', 2, 200, 'Abe 2'),
    ('a', 1, 10, 'Bea 1'),
    ('b', 1, 10, 'Bea 2'),
    ('s', 1, 100, 'Bea 3'),
  ]) {
    await _seed.track(
      uuid,
      artistId: artist,
      albumId: album,
      title: title,
      downloaded: uuid == 'b',
    );
  }
}

/// Writes [values] to the album track `a` and the single `s`.
Future<void> _write(TracksCompanion values) => (_db.update(
  _db.tracks,
)..where((track) => track.uuidId.isIn(['a', 's']))).write(values);

void _liveTests() {
  group('not on the device, live:', () {
    for (final (kind, missing, finished)
        in <(MediaKind, List<Object>, List<Object>)>[
          (MediaKind.artists, [2, 1], [2]),
          (MediaKind.albums, [20, 10], [20]),
          (MediaKind.singles, ['t', 's'], ['t']),
          (MediaKind.tracks, ['c', 't', 'a', 's'], ['c', 't']),
        ]) {
      test('${kind.name} leave with a finished download and are back when it '
          'is damaged or deleted', () async {
        await _seedLive();
        final query = ListQuery(kind: kind, filter: LibraryFilter.notOnDevice);
        final nextList = followStream(_watch(query));
        final nextCount = followStream(_repo.watchCount(query));
        Future<void> expectNext(List<Object> expected, String reason) async {
          expect(await nextList(), expected, reason: reason);
          expect(await nextCount(), expected.length, reason: reason);
        }

        await expectNext(missing, 'at first');
        const file = Value('/local/a.flac');
        await _write(const TracksCompanion(filePath: file));
        await expectNext(finished, 'finished');
        await _write(const TracksCompanion(damagedFilePath: file));
        await expectNext(missing, 'damaged');
        await _write(const TracksCompanion(damagedFilePath: Value(null)));
        await expectNext(finished, 'whole again');
        await _write(clearedDownloadColumns);
        await expectNext(missing, 'deleted');
      });
    }
  });
}
