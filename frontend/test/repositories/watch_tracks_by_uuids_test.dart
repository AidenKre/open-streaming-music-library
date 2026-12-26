import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/sync_tombstone.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';

void main() {
  test('tracks watched by their uuids come in the order asked for, follow a '
      'new title, and leave with the library', () async {
    final db = testDatabase();
    final seed = CatalogSeed(db);
    for (final (uuid, title) in const [
      ('a', 'Zinc'),
      ('b', 'Yarn'),
      ('c', 'Xylo'),
    ]) {
      await seed.track(uuid, title: title);
    }
    final watch = StreamIterator(
      BrowseRepository(db).watchTracksByUuids(const ['c', 'a', 'gone']),
    );
    addTearDown(watch.cancel);
    Future<List<String?>> next() async {
      await watch.moveNext();
      return [for (final track in watch.current) track.title];
    }

    expect(await next(), ['Xylo', 'Zinc']);
    await (db.update(db.trackmetadata)..where((t) => t.uuidId.equals('a')))
        .write(const TrackmetadataCompanion(title: Value('Amber')));
    expect(await next(), ['Xylo', 'Amber']);
    await applySyncTombstone(db, ['c']);
    expect(await next(), ['Amber']);
  });
}
