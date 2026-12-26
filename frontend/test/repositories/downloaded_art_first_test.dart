// Which of its tracks an album or an artist has its cover from when a cover on
// the device is wanted. The expected covers follow from the seed alone.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/test_database.dart';
import 'catalog_seed.dart';

const _artist = 3;
const _album = AlbumScope(artistId: _artist, albumId: 8);

void main() {
  for (final (tracks, wanted, cover) in [
    ('the first downloaded track with a cover', true, 72),
    ('the first track with a cover, when it need not be', false, 70),
  ]) {
    test('an album and its artist have the cover of $tracks', () async {
      final library = await _library(hasDownloads: true);
      expect(await _covers(library, downloadedFirst: wanted), [cover, cover]);
    });
  }

  test('without a download the cover of another track is taken', () async {
    final library = await _library(hasDownloads: false);
    expect(await _covers(library, downloadedFirst: true), [70, 70]);
  });
}

/// One album with, in its order: a track with a damaged download, one that is
/// not on the device, a download without a cover and two with one.
Future<BrowseRepository> _library({required bool hasDownloads}) async {
  final db = testDatabase();
  final seed = CatalogSeed(db);
  await seed.artist(_artist, 'Ann');
  await seed.album(_album.albumId, artistId: _artist, name: 'Air');
  for (final (number, uuid, art, isDownloaded, isDamaged) in [
    (1, 'e', 70, true, true),
    (2, 'd', 71, false, false),
    (3, 'c', null, true, false),
    (4, 'b', 72, true, false),
    (5, 'a', 73, true, false),
  ]) {
    await seed.track(
      uuid,
      artistId: _artist,
      albumId: _album.albumId,
      trackNumber: number,
      art: art,
      downloaded: hasDownloads && isDownloaded,
      damaged: hasDownloads && isDamaged,
    );
  }
  return BrowseRepository(db);
}

/// The covers of the album and of the artist.
Future<List<int?>> _covers(
  BrowseRepository library, {
  required bool downloadedFirst,
}) async => [
  (await library
          .watchAlbumSummary(_album, downloadedArtFirst: downloadedFirst)
          .first)
      ?.album
      .coverArtId,
  (await library
          .watchArtist(_artist, downloadedArtFirst: downloadedFirst)
          .first)
      ?.coverArtId,
];
