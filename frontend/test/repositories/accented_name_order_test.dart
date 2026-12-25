import 'package:drift/drift.dart' show QueryRow;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/test_database.dart';
import 'catalog_seed.dart';

late AppDatabase _db;
late BrowseRepository _repo;
late CatalogSeed _seed;

/// How accents, capital letters and white space count in the library's lists.
/// The ids run against the expected orders.
void main() {
  setUp(() {
    _db = testDatabase();
    _repo = BrowseRepository(_db);
    _seed = CatalogSeed(_db);
  });

  _artistAndAlbumTests();
  _titleTests();
  _albumOrderTests();
  _downloadTests();
}

void _artistAndAlbumTests() {
  test('artists are listed from A to Z without their accents', () async {
    for (final (id, name) in [
      (1, 'Ørsted'),
      (2, 'Zebra'),
      (3, 'Édith Piaf'),
      (4, 'The Eagles'),
      (5, 'abba'),
    ]) {
      await _seed.artist(id, name);
    }
    final artists = await _repo.watchArtists().first;
    expect(
      [for (final artist in artists) artist.name],
      ['abba', 'The Eagles', 'Édith Piaf', 'Zebra', 'Ørsted'],
    );
  });

  test('albums are listed by name in Cyrillic without regard to capital '
      'letters', () async {
    await _seed.artist(1, 'Owner');
    for (final (id, name) in [(1, 'Кино'), (2, 'ёлка'), (3, ' Алиса')]) {
      await _seed.album(id, artistId: 1, name: name);
      await _seed.track('t$id', artistId: 1, albumId: id);
    }
    final albums = await _repo
        .watchAlbumRows(ListQuery(kind: MediaKind.albums, sort: .title))
        .first;
    expect([for (final album in albums) album.id], [3, 2, 1]);
  });
}

void _titleTests() {
  for (final kind in [MediaKind.tracks, MediaKind.singles]) {
    test('${kind.name} are listed by title without their accents, and "The" '
        'counts there, in the queue too', () async {
      await _seed.artist(1, 'Owner');
      await _seed.album(1, artistId: 1, single: true);
      for (final (uuid, title) in [
        ('a', 'Zoo'),
        ('b', 'The Air'),
        ('c', 'Élan'),
        ('d', ' echo'),
        ('e', 'Ångström'),
      ]) {
        await _seed.track(uuid, artistId: 1, albumId: 1, title: title);
      }
      final query = ListQuery(kind: kind, sort: LibrarySort.title);
      final rows = await _repo.watchTrackRows(query).first;
      const inOrder = ['e', 'd', 'c', 'b', 'a'];
      expect([for (final track in rows) track.uuidId], inOrder);
      expect(await _repo.getListTrackUuids(query), inOrder);
    });
  }
}

void _albumOrderTests() {
  test('white space or an accent in the tags of one track does not part it '
      'from its album in the Tracks list and the queue', () async {
    await _seed.artist(1, 'Zoé');
    await _seed.album(1, artistId: 1, name: 'Live');
    for (final (uuid, number, artist, album) in [
      ('c', 1, 'Zoé', 'Live'),
      ('b', 2, 'Zoe', 'Live '),
      ('a', 3, 'ZOÉ', 'Live'),
    ]) {
      await _seed.track(
        uuid,
        artistId: 1,
        albumId: 1,
        artistName: artist,
        albumName: album,
        trackNumber: number,
      );
    }
    final query = ListQuery(kind: MediaKind.tracks, sort: LibrarySort.album);
    final rows = await _repo.watchTrackRows(query).first;
    expect([for (final track in rows) track.trackNumber], [1, 2, 3]);
    expect(await _repo.getListTrackUuids(query), ['c', 'b', 'a']);
  });
}

void _downloadTests() {
  test('out-of-date and damaged downloads are listed by title without their '
      'accents', () async {
    for (final (uuid, title) in [('a', 'Zoo'), ('b', 'Élan'), ('c', 'dune')]) {
      await _seed.track(uuid, title: title, downloaded: true);
    }
    await _db.customStatement('UPDATE tracks SET downloaded_at_revision = 0');
    List<String> uuids(List<QueryRow> rows) => [
      for (final row in rows) row.read<String>('uuid_id'),
    ];
    expect(uuids(await _db.watchStaleDownloads().first), ['c', 'b', 'a']);

    await _db.customStatement(
      'UPDATE tracks SET damaged_file_path = file_path',
    );
    expect(uuids(await _db.watchDamagedDownloads().first), ['c', 'b', 'a']);
  });
}
