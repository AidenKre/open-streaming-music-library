import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/follow_stream.dart';
import '../helpers/sync_tombstone.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';

late AppDatabase _db;
late BrowseRepository _repo;
late CatalogSeed _seed;

const _air = AlbumScope(artistId: 3, albumId: 8);

void main() {
  setUp(() async {
    _db = testDatabase();
    _repo = BrowseRepository(_db);
    _seed = CatalogSeed(_db);
    await _seed.artist(3, 'Ann');
    await _seed.album(8, artistId: 3, name: 'Air', year: 1999);
  });

  _factTests();
  _trackFactTests();
  _downloadFactTests();
  _watchTracksTests();
  _movedAlbumTests();
  _liveTests();
}

/// Adds a track of [_air], by default one that agrees with the others.
Future<void> _track(
  String uuid, {
  int number = 1,
  double? duration = 60.0,
  String? codec = 'flac',
  int? sampleRate = 48000,
  int? art,
}) => _seed.track(
  uuid,
  artistId: 3,
  albumId: 8,
  trackNumber: number,
  duration: duration,
  codec: codec,
  sampleRate: sampleRate,
  art: art,
);

/// Adds a track of [_air] that has a download.
Future<void> _download(
  String uuid, {
  int? fileSize = 1000,
  String? quality = '320',
  bool damaged = false,
}) => _seed.track(
  uuid,
  artistId: 3,
  albumId: 8,
  downloaded: true,
  damaged: damaged,
  fileSize: fileSize,
  quality: quality,
);

Stream<AlbumSummary?> _watch(AlbumScope album) =>
    _repo.watchAlbumSummary(album, downloadedArtFirst: false);

Future<AlbumSummary> _summary([AlbumScope album = _air]) async =>
    (await _watch(album).first)!;

void _factTests() {
  group('album summary', () {
    test('has the album and the facts of its own tracks', () async {
      await _track('b', number: 1, duration: 60.5, art: 70);
      await _track('a', number: 2, duration: 200.25, art: 60);
      await _seed.album(4, artistId: 3, name: 'Earth', year: 2005);
      await _seed.track('c', artistId: 3, albumId: 4, codec: 'mp3', art: 50);

      final summary = await _summary();

      expect(summary.album.id, 8);
      expect(summary.album.name, 'Air');
      expect(summary.album.artist, 'Ann');
      expect(summary.album.artistId, 3);
      expect(summary.album.year, 1999);
      expect(summary.album.isSingleGrouping, isFalse);
      expect(summary.album.coverArtId, 70);
      expect(summary.trackCount, 2);
      expect(summary.duration, 260.75);
      expect(summary.codec, 'flac');
      expect(summary.sampleRateHz, 48000);
    });

    test('is one for each single grouping of an artist', () async {
      for (final (id, year) in [(23, null), (22, 2001), (21, 2003)]) {
        await _seed.album(id, artistId: 3, year: year, single: true);
      }
      await _seed.track('a', artistId: 3, albumId: 23, duration: 10);
      await _seed.track('b', artistId: 3, albumId: 22, duration: 20);
      await _seed.track('c', artistId: 3, albumId: 22, duration: 30);
      await _seed.track('d', artistId: 3, albumId: 21, duration: 40);

      for (final (id, year, count, duration) in [
        (23, null, 1, 10.0),
        (22, 2001, 2, 50.0),
        (21, 2003, 1, 40.0),
      ]) {
        final summary = await _summary(AlbumScope(artistId: 3, albumId: id));

        expect(summary.album.id, id);
        expect(summary.album.name, isNull);
        expect(summary.album.artist, 'Ann');
        expect(summary.album.year, year);
        expect(summary.album.isSingleGrouping, isTrue);
        expect(summary.trackCount, count, reason: '$year');
        expect(summary.duration, duration, reason: '$year');
      }
    });

    test('is null for an album without a track and for one the library does '
        'not have', () async {
      const unknown = AlbumScope(artistId: 3, albumId: 99);

      expect(await _watch(_air).first, isNull);
      expect(await _watch(unknown).first, isNull);
    });

    test('equals the one read before while nothing changed', () async {
      await _track('a', art: 70);

      expect(await _summary(), await _summary());
    });
  });
}

void _trackFactTests() {
  group('album summary of tracks that differ', () {
    test('has no length when one track has none', () async {
      await _track('a');
      await _track('b', duration: null);

      final summary = await _summary();

      expect(summary.duration, isNull);
      expect(summary.trackCount, 2);
    });

    for (final (name, codec) in [('another', 'mp3'), ('an unknown', null)]) {
      test('has no codec when one track has $name one', () async {
        await _track('a');
        await _track('b');
        await _track('c', codec: codec);

        final summary = await _summary();

        expect(summary.codec, isNull);
        expect(summary.sampleRateHz, 48000);
      });
    }

    for (final (name, rate) in [('another', 44100), ('an unknown', null)]) {
      test('has no sample rate when one track has $name one', () async {
        await _track('a');
        await _track('b');
        await _track('c', sampleRate: rate);

        final summary = await _summary();

        expect(summary.sampleRateHz, isNull);
        expect(summary.codec, 'flac');
      });
    }
  });
}

void _downloadFactTests() {
  group('album summary of downloads', () {
    test('has the room and the quality of the tracks on the device', () async {
      await _track('a');
      await _download('b', fileSize: 1000);
      await _download('c', fileSize: 2500);

      final summary = await _summary();

      expect(summary.trackCount, 3);
      expect(summary.downloadedCount, 2);
      expect(summary.downloadedBytes, 3500);
      expect(summary.downloadedQuality, '320');
    });

    test('has no room and no quality when nothing is on the device', () async {
      await _track('a');

      final summary = await _summary();

      expect(summary.downloadedCount, 0);
      expect(summary.downloadedBytes, isNull);
      expect(summary.downloadedQuality, isNull);
    });

    test('has no room when the size of one download is unknown', () async {
      await _download('a');
      await _download('b', fileSize: null);

      final summary = await _summary();

      expect(summary.downloadedBytes, isNull);
      expect(summary.downloadedCount, 2);
      expect(summary.downloadedQuality, '320');
    });

    for (final (name, quality) in [('another', '128'), ('an unknown', null)]) {
      test('has no quality when one download has $name one', () async {
        await _download('a');
        await _download('b');
        await _download('c', quality: quality);

        final summary = await _summary();

        expect(summary.downloadedQuality, isNull);
        expect(summary.downloadedBytes, 3000);
      });
    }

    test('leaves out the size and quality of a damaged download', () async {
      await _download('a', fileSize: 1000);
      await _download('b', fileSize: 400, quality: '128', damaged: true);
      await _download('c', fileSize: null, quality: null, damaged: true);

      final summary = await _summary();

      expect(summary.trackCount, 3);
      expect(summary.downloadedCount, 1);
      expect(summary.downloadedBytes, 1000);
      expect(summary.downloadedQuality, '320');
    });
  });
}

void _watchTracksTests() {
  group('album summary and track list', () {
    test('count the same tracks, on the device and in all', () async {
      await _track('a');
      await _download('b');
      await _download('c');
      await _download('d', damaged: true);
      await _seed.track(
        'e',
        artistId: 3,
        albumId: 8,
        artistName: 'Ann feat. Guest',
        downloaded: true,
      );
      await _seed.album(2, artistId: 3, name: 'Damaged');
      await _seed.track('f', artistId: 3, albumId: 2, damaged: true);

      for (final (albumId, count, downloaded) in [(8, 5, 3), (2, 1, 0)]) {
        final album = AlbumScope(artistId: 3, albumId: albumId);
        final summary = await _summary(album);
        final tracks = await _repo.watchTracks(album: album).first;

        expect(summary.trackCount, count);
        expect(summary.trackCount, tracks.length);
        expect(summary.downloadedCount, downloaded);
        expect(
          summary.downloadedCount,
          tracks.where((track) => track.isDownloaded).length,
        );
      }
    });
  });
}

void _movedAlbumTests() {
  test('an album that has moved to another artist before its songs lists, '
      'counts and plays all of them, a song with a guest too', () async {
    await _seed.artist(1, 'Bea');
    await _track('b', number: 1);
    await _seed.track(
      'a',
      artistId: 3,
      albumId: 8,
      trackNumber: 2,
      artistName: 'Ann feat. Cy',
    );
    await _download('c');
    final next = followStream(_repo.watchTracks(album: _air));
    expect(_uuidsOf(await next()), ['b', 'c', 'a']);

    await _db
        .update(_db.albums)
        .write(const AlbumsCompanion(artistId: Value(1)));

    final played = await _repo.getTracksForScope(_air, offline: false);
    expect(_uuidsOf(played), ['b', 'c', 'a']);
    final listed = await _repo.watchTracks(album: _air).first;
    expect(_uuidsOf(listed), ['b', 'c', 'a']);
    final summary = await _summary();
    expect(summary.trackCount, 3);
    expect(summary.downloadedCount, 1);
    expect(summary.album.artist, 'Bea');
    expect(summary.scope, const AlbumScope(artistId: 1, albumId: 8));
    expect(await _repo.watchCount(ListQuery.album(_air)).first, 3);
    expect(await _repo.getTrackUuidsByAlbum([8], filters: const {}), {
      8: ['b', 'c', 'a'],
    });
    expect(
      await _repo.hasTrackAmong(
        artistIds: [],
        albumIds: [8],
        uuids: [],
        filter: LibraryFilter.downloaded,
      ),
      isTrue,
    );
  });
}

List<String> _uuidsOf(List<TrackUI> tracks) => [
  for (final track in tracks) track.uuidId,
];

Future<void> _writeTrack(String uuid, TracksCompanion values) => (_db.update(
  _db.tracks,
)..where((track) => track.uuidId.equals(uuid))).write(values);

void _liveTests() {
  group('live album summary', () {
    test('follows a download that finishes, breaks and is deleted', () async {
      await _track('a');
      await _track('b');
      final next = followStream(_watch(_air));
      expect((await next())!.downloadedCount, 0);

      await _writeTrack(
        'a',
        const TracksCompanion(
          filePath: Value('/local/a.flac'),
          fileSizeBytes: Value(700),
          downloadedQuality: Value('original'),
        ),
      );
      final finished = (await next())!;
      expect(finished.downloadedCount, 1);
      expect(finished.downloadedBytes, 700);
      expect(finished.downloadedQuality, 'original');

      await _writeTrack(
        'a',
        const TracksCompanion(damagedFilePath: Value('/local/a.flac')),
      );
      expect((await next())!.downloadedCount, 0);

      await _writeTrack(
        'a',
        const TracksCompanion(damagedFilePath: Value(null)),
      );
      expect((await next())!.downloadedCount, 1);

      await _writeTrack('a', clearedDownloadColumns);
      final deleted = (await next())!;
      expect(deleted.downloadedCount, 0);
      expect(deleted.downloadedBytes, isNull);
      expect(deleted.downloadedQuality, isNull);
      expect(deleted.trackCount, 2);
    });

    test('follows a new name, year, artist name and cover', () async {
      await _track('a', art: 70);
      final next = followStream(_watch(_air));
      expect((await next())!.album.name, 'Air');

      await _db
          .update(_db.albums)
          .write(const AlbumsCompanion(name: Value('Water')));
      expect((await next())!.album.name, 'Water');

      await _db
          .update(_db.albums)
          .write(const AlbumsCompanion(year: Value(2024)));
      expect((await next())!.album.year, 2024);

      await _db
          .update(_db.artists)
          .write(const ArtistsCompanion(name: Value('Bea')));
      expect((await next())!.album.artist, 'Bea');

      await _db
          .update(_db.trackmetadata)
          .write(const TrackmetadataCompanion(coverArtId: Value(71)));
      expect((await next())!.album.coverArtId, 71);
    });

    test('is null once the last track has left, and is back with the next '
        'one', () async {
      await _track('a');
      await _track('b');
      final next = followStream(_watch(_air));
      expect((await next())!.trackCount, 2);

      await applySyncTombstone(_db, ['a']);
      expect((await next())!.trackCount, 1);

      await applySyncTombstone(_db, ['b']);
      expect(await next(), isNull);

      await _db.transaction(() async {
        await _seed.artist(3, 'Ann');
        await _seed.album(8, artistId: 3, name: 'Air', year: 1999);
        await _track('c');
      });
      expect((await next())!.trackCount, 1);
    });
  });
}
