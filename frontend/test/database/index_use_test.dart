// The questions that are asked again and again are answered through an index,
// and not by reading every track.

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';
import '../repositories/catalog_seed.dart';

late AppDatabase _db;
late SelectRecorder _recorder;

void main() {
  setUp(() async {
    _recorder = SelectRecorder(capture: true);
    _db = testDatabase(interceptor: _recorder);
    final seed = CatalogSeed(_db);
    await seed.artist(1, 'Ann');
    await seed.album(10, artistId: 1, name: 'One');
    await seed.track('kept', artistId: 1, albumId: 10, art: 7, damaged: true);
    await seed.track('online', artistId: 1, albumId: 10, art: 8);
    _recorder.reset();
  });

  _coverTests();
  _genreTests();
  _albumTests();
}

/// The steps of the plan of the only statement since the last reset.
Future<List<String>> _onlyPlan() =>
    _db.planTextsOf(_recorder.statements.single);

final _fullScan = startsWith('SCAN');

void _coverTests() {
  test('whether a download uses a cover is looked up by the cover', () async {
    expect(await _db.coverArtUsedByDownload(7), isTrue);
    _recorder.reset();
    expect(await _db.coverArtUsedByDownload(8), isFalse);

    final plan = await _onlyPlan();
    expect(plan, contains(contains('idx_tm_cover_art_id (cover_art_id=?)')));
    expect(plan, isNot(contains(_fullScan)));
  });
}

void _genreTests() {
  test(
    'tracks and queues have no index that no query needs, and the genres '
    'that begin with a text are read from the one that ignores case',
    () async {
      final indexes = await _db
          .customSelect(
            "SELECT name FROM sqlite_master WHERE type = 'index' "
            "AND sql IS NOT NULL AND tbl_name IN ('trackmetadata', "
            "'queue_session_items', 'queue_session_play_order')",
          )
          .get();
      expect(
        [for (final row in indexes) row.read<String>('name')],
        unorderedEquals([
          ...['idx_artist', 'idx_album_artist', 'idx_tm_artist_id'],
          ...['idx_tm_album_id', 'idx_tm_cover_art_id', 'idx_genre_nocase'],
          ...['idx_tm_library_queue_order', 'idx_tm_title_order'],
          'idx_tm_artist_queue_order',
          'idx_queue_session_items_session_uuid',
        ]),
      );
      await (_db.update(_db.trackmetadata)
            ..where((t) => t.uuidId.equals('kept')))
          .write(const TrackmetadataCompanion(genre: Value('Jazz')));
      _recorder.reset();

      expect(await _db.genreSuggestions('jA'), ['Jazz']);

      final plan = await _onlyPlan();
      expect(plan, contains(contains('idx_genre_nocase')));
      expect(plan, isNot(contains(_fullScan)));
    },
  );
}

void _albumTests() {
  test("an album's tracks and their file facts are read through the index "
      'of the album', () async {
    final repository = BrowseRepository(_db);
    const album = AlbumScope(artistId: 1, albumId: 10);
    for (final read in <Future<void> Function()>[
      () => repository.watchTracks(album: album).first,
      () =>
          repository.watchAlbumSummary(album, downloadedArtFirst: false).first,
      () => repository.watchAlbumFileFacts([10]).first,
      () => repository.getTrackUuidsByAlbum([10], filters: const {}),
      () => _db.getTracks(
        albumId: 10,
        orderBy: [OrderParameter(column: 'created_at', isAscending: false)],
      ),
    ]) {
      _recorder.reset();
      await read();

      final plan = await _onlyPlan();
      expect(plan, contains(contains('idx_tm_album_id (album_id=?)')));
      expect(plan, isNot(contains(startsWith('SCAN tm'))));
    }
  });
}
