import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/ui/album_file_facts.dart';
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

  _factTests();
  _askedTests();
  _liveTests();
}

/// Adds the album [id] of artist 1 with a track `<id>-<n>` for each of
/// [files]: its codec and its size on the server.
Future<void> _album(
  int id,
  List<(String?, int?)> files, {
  bool downloaded = false,
}) async {
  await _seed.album(id, artistId: 1, name: 'Album $id');
  for (final (n, (codec, size)) in files.indexed) {
    await _seed.track(
      '$id-$n',
      artistId: 1,
      albumId: id,
      codec: codec,
      masterSize: size,
      downloaded: downloaded,
      fileSize: downloaded ? 7 : null,
    );
  }
}

AlbumFileFacts _facts(String? codec, int? size) =>
    AlbumFileFacts(codec: codec, masterSizeBytes: size);

void _factTests() {
  test('the file facts of an album are the codec all its tracks have and the '
      'size of all files, each null when it is not that of all', () async {
    await _album(17, [('flac', 100), ('flac', 250)]);
    await _album(16, [('flac', 10), ('mp3', 20), ('flac', 30)]);
    await _album(15, [('mp3', 5), ('mp3', null)]);
    await _album(14, [('flac', 1), (null, 2)]);
    await _album(13, [(null, null), (null, null)]);
    await _album(12, [('aac', 40), ('aac', 50)], downloaded: true);

    expect(await _repo.watchAlbumFileFacts([12, 13, 14, 15, 16, 17]).first, {
      17: _facts('flac', 350),
      16: _facts(null, 60),
      15: _facts('mp3', null),
      14: _facts(null, 3),
      13: _facts(null, null),
      12: _facts('aac', 90),
    });
  });

  test("the file facts of an album are those of its own artist's "
      'tracks', () async {
    await _seed.artist(2, 'Guest');
    await _album(11, [('flac', 100)]);
    await _album(10, []);
    for (final album in [10, 11]) {
      await _seed.track(
        'guest-$album',
        artistId: 2,
        albumId: album,
        codec: 'mp3',
      );
    }

    expect(await _repo.watchAlbumFileFacts([10, 11]).first, {
      11: _facts('flac', 100),
    });
  });
}

void _askedTests() {
  group('album file facts asked for', () {
    test('leave out an album that was not asked for or is not in the '
        'library, and count one asked for twice once', () async {
      await _album(12, [('flac', 100)]);
      await _album(11, [('mp3', 20)]);

      expect(await _repo.watchAlbumFileFacts([12, 99, 12]).first, {
        12: _facts('flac', 100),
      });
      expect(await _repo.watchAlbumFileFacts([]).first, isEmpty);
    });

    test('are read in one statement with one variable for a page, for a '
        'further page, and for more albums than a statement has '
        'variables', () async {
      for (var id = 4; id > 0; id--) {
        await _album(id, [('flac', id * 10)]);
      }

      for (final count in [2, 4, 40000]) {
        _selects.reset();
        final facts = await _repo.watchAlbumFileFacts([
          for (var id = 1; id <= count; id++) id,
        ]).first;

        expect(facts, {
          for (final (id, size) in [(1, 10), (2, 20), (3, 30), (4, 40)])
            if (id <= count) id: _facts('flac', size),
        });
        expect(_selects.selects, 1, reason: '$count albums');
        expect(_selects.statements.single.args, hasLength(1));
      }
    });
  });
}

void _liveTests() {
  test('live album file facts follow a converted file and a size that becomes '
      'known', () async {
    await _album(12, [('flac', 100), ('mp3', null)]);
    final next = followStream(_repo.watchAlbumFileFacts([12]));
    expect(await next(), {12: _facts(null, null)});

    await (_db.update(_db.tracks)..where((t) => t.uuidId.equals('12-1'))).write(
      const TracksCompanion(masterSizeBytes: Value(20)),
    );
    expect(await next(), {12: _facts(null, 120)});

    await (_db.update(_db.trackmetadata)..where((t) => t.uuidId.equals('12-0')))
        .write(const TrackmetadataCompanion(codec: Value('mp3')));
    expect(await next(), {12: _facts('mp3', 120)});
  });
}
