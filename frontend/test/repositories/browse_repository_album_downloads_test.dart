import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/ui/album_downloads.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/follow_stream.dart';
import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';

late SelectRecorder _selects;
late AppDatabase _db;
late BrowseRepository _repo;
late CatalogSeed _seed;

void main() {
  setUp(() async {
    _selects = SelectRecorder(capture: true);
    _db = testDatabase(interceptor: _selects);
    _repo = BrowseRepository(_db);
    _seed = CatalogSeed(_db);
    await _seed.artist(1, 'Ann');
  });

  _orderTests();
  _countedTests();
  _askedTests();
  _liveTests();
}

/// Adds the album [id] of [artistId] with a downloaded track `<id>-<n>` for
/// each of [sizes]; null is a size that is not known.
Future<void> _album(
  int id,
  String? title,
  List<int?> sizes, {
  int artistId = 1,
  bool single = false,
}) async {
  await _seed.album(id, artistId: artistId, name: title, single: single);
  for (final (n, size) in sizes.indexed) {
    await _seed.track(
      '$id-$n',
      artistId: artistId,
      albumId: id,
      downloaded: true,
      fileSize: size,
    );
  }
}

AlbumDownloads _downloads(int id, String? title, int tracks, int? bytes) =>
    AlbumDownloads(albumId: id, title: title, trackCount: tracks, bytes: bytes);

Future<List<int>> _ids({Iterable<int>? albumIds, int? limit}) async => [
  for (final album
      in (await _repo
              .watchDownloadsByAlbum(albumIds: albumIds, limit: limit)
              .first)
          .albums)
    album.albumId,
];

void _orderTests() {
  test('downloads by album come by size, largest first, equal sizes by title, '
      'and an album with an unknown size last', () async {
    await _album(1, 'Alone', [null]);
    await _album(2, 'Beta', [300, null]);
    await _album(3, 'the Cello', [30, 20]);
    await _album(4, 'Delta', [50]);
    await _album(5, 'bravo', [50]);
    await _album(6, 'Zulu', [900]);
    await _album(7, 'Small', [0]);
    await _album(8, null, [50]);
    await _seed.artist(2, 'Bob');
    await _album(9, 'Delta', [50], artistId: 2);

    final all = await _repo.watchDownloadsByAlbum().first;

    expect(all.albums, [
      _downloads(6, 'Zulu', 1, 900),
      _downloads(5, 'bravo', 1, 50),
      _downloads(3, 'the Cello', 2, 50),
      _downloads(4, 'Delta', 1, 50),
      _downloads(9, 'Delta', 1, 50),
      _downloads(8, null, 1, 50),
      _downloads(7, 'Small', 1, 0),
      _downloads(1, 'Alone', 1, null),
      _downloads(2, 'Beta', 2, null),
    ]);
    expect(all.albumCount, 9);
  });
}

void _countedTests() {
  test('downloads by album count what the Downloaded view has: no damaged '
      'download, no track that is not downloaded, no single', () async {
    await _album(11, 'Whole', [100]);
    await _seed.track('11-streamed', artistId: 1, albumId: 11);
    await _seed.track(
      '11-guest',
      artistId: 1,
      albumId: 11,
      artistName: 'artist-1 feat. Guest',
      downloaded: true,
      fileSize: 10,
    );
    await _seed.track(
      '11-damaged',
      artistId: 1,
      albumId: 11,
      damaged: true,
      fileSize: 7000,
    );
    await _album(12, 'All damaged', []);
    await _seed.track(
      '12-damaged',
      artistId: 1,
      albumId: 12,
      damaged: true,
      fileSize: 8000,
    );
    await _album(13, null, [9000], single: true);
    await _seed.track('no-album', artistId: 1, downloaded: true, fileSize: 1);

    final all = await _repo.watchDownloadsByAlbum().first;

    expect(all.albums, [_downloads(11, 'Whole', 2, 110)]);
    expect(all.albumCount, 1);
  });
}

void _askedTests() {
  test('the first few downloads by album come with the number of all, also '
      'when there are fewer or none', () async {
    final none = await _repo.watchDownloadsByAlbum(limit: 2).first;
    expect(none.albums, isEmpty);
    expect(none.albumCount, 0);

    await _album(1, 'One', [10]);
    final fewer = await _repo.watchDownloadsByAlbum(limit: 2).first;
    expect(fewer.albums, [_downloads(1, 'One', 1, 10)]);
    expect(fewer.albumCount, 1);

    await _album(2, 'Two', [20]);
    await _album(3, 'Three', [30]);
    await _album(4, 'Four', [null]);
    expect(await _ids(limit: 2), [3, 2]);
    expect((await _repo.watchDownloadsByAlbum(limit: 2).first).albumCount, 4);
  });

  test('downloads by album of given albums leave the others out, in one '
      'statement with the ids as one variable', () async {
    await _album(1, 'One', [10]);
    await _album(2, 'Two', [20]);
    await _album(3, 'Three', [30]);
    await _album(4, 'Nothing here', []);

    _selects.reset();
    final asked = await _repo
        .watchDownloadsByAlbum(albumIds: [1, 4, 3, 1, 99])
        .first;
    expect(asked.albums, [
      _downloads(3, 'Three', 1, 30),
      _downloads(1, 'One', 1, 10),
    ]);
    expect(asked.albumCount, 2);
    expect(_selects.selects, 1);

    expect(await _ids(albumIds: []), isEmpty);
    expect(await _ids(albumIds: [for (var id = 2; id < 40000; id++) id]), [
      3,
      2,
    ]);
  });
}

void _liveTests() {
  test('live downloads by album follow a finished, a damaged and a deleted '
      'download and a new title', () async {
    await _album(1, 'One', [10]);
    await _album(2, 'Two', [20]);
    await _seed.track('1-new', artistId: 1, albumId: 1);
    final next = followStream(_repo.watchDownloadsByAlbum(limit: 1));
    Future<void> write(String uuid, TracksCompanion row) => (_db.update(
      _db.tracks,
    )..where((t) => t.uuidId.equals(uuid))).write(row);
    Future<void> expectNext(AlbumDownloads first, int count) async {
      final now = await next();
      expect(now.albums, [first]);
      expect(now.albumCount, count);
    }

    await expectNext(_downloads(2, 'Two', 1, 20), 2);

    await write(
      '1-new',
      const TracksCompanion(
        filePath: Value('/local/1-new.flac'),
        fileSizeBytes: Value(15),
      ),
    );
    await expectNext(_downloads(1, 'One', 2, 25), 2);

    await write(
      '1-0',
      const TracksCompanion(damagedFilePath: Value('/local/1-0.flac')),
    );
    await expectNext(_downloads(2, 'Two', 1, 20), 2);

    await write('2-0', clearedDownloadColumns);
    await expectNext(_downloads(1, 'One', 1, 15), 1);

    await (_db.update(_db.albums)..where((a) => a.id.equals(1))).write(
      const AlbumsCompanion(name: Value('Uno')),
    );
    await expectNext(_downloads(1, 'Uno', 1, 15), 1);
  });
}
