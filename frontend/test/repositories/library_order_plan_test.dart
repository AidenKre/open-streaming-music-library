// An index of an order serves it to the statements the app runs, so neither a
// window of the Tracks list nor a tap sorts the whole library,
// and no album or artist reads the tracks of all the others.

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/query_probes.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';

late AppDatabase _db;
late SelectRecorder _recorder;

void main() {
  setUp(() async {
    _recorder = SelectRecorder(capture: true);
    _db = testDatabase(interceptor: _recorder);
    await seedTestBinding(_db);
    await CatalogSeed(_db).track('a');
    _recorder.reset();
  });

  test('a window of the whole library is read in the order of the '
      'index', () async {
    await BrowseRepository(_db).watchTracks(limit: 100).first;
    await _expectServedByIndex('FROM trackmetadata');
  });

  for (final filter in LibraryFilter.values) {
    test('a page of the Tracks list by album, filter ${filter.name}, is read '
        'in the order of the index', () async {
      final query = ListQuery(
        kind: MediaKind.tracks,
        sort: LibrarySort.album,
        filter: filter,
      );
      await BrowseRepository(_db).watchTrackRows(query, limit: 100).first;
      await _expectServedByIndex('FROM trackmetadata');
    });
  }

  test("an album's or artist's cover is looked up among its own "
      'tracks', () async {
    final repo = BrowseRepository(_db);
    await repo.watchAlbumRows(ListQuery(kind: MediaKind.albums)).first;
    await repo.watchArtistRows(ListQuery(kind: MediaKind.artists)).first;
    for (final (table, column) in [
      ('FROM albums', 'album_id'),
      ('FROM artists', 'artist_id'),
    ]) {
      final reads = (await _planOf(
        table,
      )).where((d) => d.startsWith('SEARCH tm '));
      expect(reads, hasLength(2), reason: 'membership and cover: $reads');
      expect(reads, everyElement(contains('($column=?)')));
    }
  });

  test("artists' facts are read from their own tracks alone", () async {
    await BrowseRepository(_db).watchArtistFacts([1, 2]).first;
    final reads = (await _planOf(
      'json_each',
    )).where((d) => RegExp(r'^(SEARCH|SCAN) tm\b').hasMatch(d));
    expect(reads, contains(contains('(artist_id=?)')), reason: 'numbers');
    expect(reads, everyElement(matches(r'\((artist|album)_id=\?\)')));
  });

  test("albums' file facts are read from their own tracks alone", () async {
    await BrowseRepository(_db).watchAlbumFileFacts([1, 2]).first;
    final reads = (await _planOf(
      'json_each',
    )).where((d) => RegExp(r'^(SEARCH|SCAN) tm\b').hasMatch(d));
    expect(reads.single, matches(r'\((artist_id=\? AND )?album_id=\?'));
  });

  test('the queue of a tap in the whole library is filled in the order of '
      'the index', () async {
    await BrowseRepository(
      _db,
    ).getListTrackUuids(ListQuery(kind: MediaKind.tracks, sort: .album));
    await _expectServedByIndex('FROM trackmetadata');
  });

  _orderedPageTests();
}

/// The steps of the query plan of the one recorded statement with [text].
Future<List<String>> _planOf(String text) async {
  final statement = _recorder.statements.singleWhere(
    (s) => s.sql.contains(text),
  );
  return _db.planTextsOf(statement);
}

/// Expects that the one recorded statement with [text] reads the tracks in
/// the order of [index]; only rows that are equal up to the [sorted] terms may
/// still be sorted.
Future<void> _expectServedByIndex(
  String text, {
  String index = 'idx_tm_library_queue_order',
  String sorted = 'LAST TERM',
}) async {
  final details = await _planOf(text);
  expect(
    details.where((d) => d.contains(index)),
    hasLength(1),
    reason: 'read through the index of the order:\n$details',
  );
  expect(
    details.where((d) => d.contains('TEMP B-TREE')),
    everyElement('USE TEMP B-TREE FOR $sorted OF ORDER BY'),
    reason: 'the index gives the order:\n$details',
  );
}

void _orderedPageTests() {
  for (final (sort, index, sorted) in [
    (LibrarySort.title, 'idx_tm_title_order', 'LAST TERM'),
    // What was added at one time is sorted album by album.
    (LibrarySort.dateAdded, 'idx_tracks_added_order', 'LAST 5 TERMS'),
  ]) {
    test('the first page of the Tracks list by ${sort.name} is read in the '
        'order of $index, whatever the filter', () async {
      for (final filter in LibraryFilter.values) {
        _recorder.reset();
        final query = ListQuery(
          kind: MediaKind.tracks,
          sort: sort,
          filter: filter,
        );
        await BrowseRepository(_db).watchTrackRows(query, limit: 100).first;
        await _expectServedByIndex(
          'FROM trackmetadata',
          index: index,
          sorted: sorted,
        );
      }
    });
  }

  test('the Tracks list by date added sorts only what was added at one time, '
      'and reads one artist or a search without the whole library', () async {
    final repo = BrowseRepository(_db);
    Future<List<String>> planOf({int? artistId, String text = ''}) async {
      _recorder.reset();
      final query = ListQuery(
        kind: MediaKind.tracks,
        sort: LibrarySort.dateAdded,
        artistId: artistId,
        searchText: text,
      );
      await repo.watchTrackRows(query, limit: 100).first;
      return _planOf('FROM trackmetadata');
    }

    expect(
      await planOf(),
      contains('USE TEMP B-TREE FOR LAST 5 TERMS OF ORDER BY'),
    );
    for (final plan in [
      await planOf(artistId: 1),
      await planOf(text: 'track'),
    ]) {
      expect(plan, everyElement(isNot(contains('idx_tracks_added_order'))));
    }
  });
}
