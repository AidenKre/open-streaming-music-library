// The cover of an album and of an artist on an open page, while the connection
// goes and returns.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';

import '../helpers/run_async_until.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';
import '../helpers/test_offline.dart';
import '../repositories/catalog_seed.dart';

const _artist = 3;
const _album = AlbumScope(artistId: _artist, albumId: 8);

void main() {
  for (final (item, cover) in [
    (
      'an album',
      albumSummaryProvider(
        _album,
      ).select((read) => read.value?.album.coverArtId),
    ),
    (
      'an artist',
      libraryArtistProvider(_artist).select((read) => read.value?.coverArtId),
    ),
    (
      'the menu of an artist',
      artistSummaryProvider(
        _artist,
      ).select((read) => read.value?.artist.coverArtId),
    ),
  ]) {
    test(
      'offline $item shows the cover of its downloaded track, and none of '
      'its changes leaves it without one',
      () => _follow(cover),
    );
  }
}

Future<void> _follow(ProviderListenable<int?> cover) async {
  final db = testDatabase();
  final seed = CatalogSeed(db);
  await seed.artist(_artist, 'Ann');
  await seed.album(_album.albumId, artistId: _artist, name: 'Air');
  for (final (number, uuid, art) in [(1, 'b', 70), (2, 'a', 71)]) {
    await seed.track(
      uuid,
      artistId: _artist,
      albumId: _album.albumId,
      trackNumber: number,
      art: art,
      downloaded: art == 71,
    );
  }
  final offline = TestOffline(false);
  final container = testContainer(
    db: db,
    overrides: [offlineModeProvider.overrideWith(() => offline)],
  )..listen(offlineModeProvider, (_, _) {});
  final shown = <int?>[];
  container.listen(cover, (_, id) => shown.add(id));
  Future<void> untilShown(List<int?> covers) async {
    await turnsUntil(
      () => shown.length >= covers.length,
      reason: '$covers after $shown',
    );
    expect(shown, covers);
  }

  await untilShown([70]);
  offline.set(true);
  await untilShown([70, 71]);
  offline.set(false);
  await untilShown([70, 71, 70]);
}
