import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/follow_stream.dart';
import '../helpers/sync_tombstone.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';

void main() {
  test('an artist is followed through a new name until they leave the library, '
      'whatever becomes of another', () async {
    final db = testDatabase();
    final seed = CatalogSeed(db);
    for (final (id, name) in [(2, 'Ann'), (1, 'Bo')]) {
      await seed.artist(id, name);
      await seed.album(id + 10, artistId: id, name: 'Air');
      await seed.track('t$id', artistId: id, albumId: id + 10);
    }
    final next = followStream(
      BrowseRepository(
        db,
      ).watchArtist(2, downloadedArtFirst: false).map((artist) => artist?.name),
    );
    expect(await next(), 'Ann');

    await (db.update(db.artists)..where((artist) => artist.id.equals(2))).write(
      const ArtistsCompanion(name: Value('Anna')),
    );
    expect(await next(), 'Anna');

    await applySyncTombstone(db, ['t1']);
    expect(await next(), 'Anna');

    await applySyncTombstone(db, ['t2']);
    expect(await next(), isNull);
  });

  test(
    'an artist without a track is there, and an unknown one is not',
    () async {
      final db = testDatabase();
      await CatalogSeed(db).artist(2, 'Ann');
      final library = BrowseRepository(db);
      Future<String?> nameOf(int id) async =>
          (await library.watchArtist(id, downloadedArtFirst: false).first)
              ?.name;
      expect(await nameOf(2), 'Ann');
      expect(await nameOf(1), isNull);
    },
  );
}
