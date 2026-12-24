// An index of an order serves it to the statements the app runs, so neither a
// window of the Tracks list nor a tap sorts the whole library,
// and no album or artist reads the tracks of all the others.

import 'package:drift/drift.dart' show QueryExecutor, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/collection_ordering.dart';
import 'package:frontend/repositories/queue_repository.dart';

import '../helpers/query_probes.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';

void main() {
  late AppDatabase db;
  late _StatementRecorder recorder;

  setUp(() async {
    recorder = _StatementRecorder();
    db = testDatabase(interceptor: recorder);
    await seedTestBinding(db);
    await CatalogSeed(db).track('a');
    recorder.reset();
  });

  /// The steps of the query plan of the one recorded statement with [text].
  Future<List<String>> planOf(String text) async {
    final statement = recorder.statements.singleWhere(
      (s) => s.sql.contains(text),
    );
    final plan = await db
        .customSelect(
          'EXPLAIN QUERY PLAN ${statement.sql}',
          variables: [for (final a in statement.args) Variable(a)],
        )
        .get();
    return [for (final r in plan) r.read<String>('detail')];
  }

  /// Expects that the one recorded statement with [text] reads the tracks in
  /// the order of [index]; only rows equal up to the uuid may still be sorted.
  Future<void> expectServedByIndex(
    String text, {
    String index = 'idx_tm_library_queue_order',
  }) async {
    final details = await planOf(text);
    expect(
      details.where((d) => d.contains(index)),
      hasLength(1),
      reason: 'read through the index of the order:\n$details',
    );
    expect(
      details.where((d) => d.contains('TEMP B-TREE')),
      everyElement('USE TEMP B-TREE FOR LAST TERM OF ORDER BY'),
      reason: 'the index gives the order:\n$details',
    );
  }

  test('a window of the whole library is read in the order of the '
      'index', () async {
    await BrowseRepository(db).watchTracks(limit: 100).first;
    await expectServedByIndex('FROM trackmetadata');
  });

  for (final filter in LibraryFilter.values) {
    test('a page of the Tracks list by album, filter ${filter.name}, is read '
        'in the order of the index', () async {
      final query = ListQuery(
        kind: MediaKind.tracks,
        sort: LibrarySort.album,
        filter: filter,
      );
      await BrowseRepository(db).watchTrackRows(query, limit: 100).first;
      await expectServedByIndex('FROM trackmetadata');
    });
  }

  for (final (sort, index) in [
    (LibrarySort.title, 'idx_tm_title_order'),
    (LibrarySort.dateAdded, 'idx_tracks_added_order'),
  ]) {
    test('the first page of the Tracks list by ${sort.name} is read in the '
        'order of $index, whatever the filter', () async {
      for (final filter in LibraryFilter.values) {
        recorder.reset();
        final query = ListQuery(
          kind: MediaKind.tracks,
          sort: sort,
          filter: filter,
        );
        await BrowseRepository(db).watchTrackRows(query, limit: 100).first;
        await expectServedByIndex('FROM trackmetadata', index: index);
      }
    });
  }

  test("an album's or artist's cover is looked up among its own "
      'tracks', () async {
    final repo = BrowseRepository(db);
    await repo.watchAlbumRows(ListQuery(kind: MediaKind.albums)).first;
    await repo.watchArtistRows(ListQuery(kind: MediaKind.artists)).first;
    for (final (table, column) in [
      ('FROM albums', 'album_id'),
      ('FROM artists', 'artist_id'),
    ]) {
      final reads = (await planOf(
        table,
      )).where((d) => d.startsWith('SEARCH tm '));
      expect(reads, hasLength(2), reason: 'membership and cover: $reads');
      expect(reads, everyElement(contains('($column=?)')));
    }
  });

  test("artists' facts are read from their own tracks alone", () async {
    await BrowseRepository(db).watchArtistFacts([1, 2]).first;
    final reads = (await planOf(
      'json_each',
    )).where((d) => RegExp(r'^(SEARCH|SCAN) tm\b').hasMatch(d));
    expect(reads, contains(contains('(artist_id=?)')), reason: 'numbers');
    expect(reads, everyElement(matches(r'\((artist|album)_id=\?\)')));
  });

  test("albums' file facts are read from their own tracks alone", () async {
    await BrowseRepository(db).watchAlbumFileFacts([1, 2]).first;
    final reads = (await planOf(
      'json_each',
    )).where((d) => RegExp(r'^(SEARCH|SCAN) tm\b').hasMatch(d));
    expect(reads.single, matches(r'\((artist_id=\? AND )?album_id=\?'));
  });

  test('the queue of a tap in the whole library is filled in the order of '
      'the index', () async {
    await QueueRepository(db).createSessionFromQuery(
      sourceType: 'library',
      currentUuid: 'a',
      orderBy: CollectionOrdering.tracksFor(null),
    );
    await expectServedByIndex('INSERT INTO queue_session_items');
  });
}

/// Keeps the statements run without a result too, such as the queue insert.
class _StatementRecorder extends SelectRecorder {
  _StatementRecorder() : super(capture: true);

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    statements.add((sql: statement, args: List<Object?>.of(args)));
    return super.runCustom(executor, statement, args);
  }
}
