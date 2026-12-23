// The library order's index serves that order to the statements the app runs,
// so neither a window of the Tracks list nor a tap sorts the whole library.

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

  /// Expects that the one recorded statement with [text] reads the tracks in
  /// the index's order; only rows equal up to the uuid may still be sorted.
  Future<void> expectServedByIndex(String text) async {
    final statement = recorder.statements.singleWhere(
      (s) => s.sql.contains(text),
    );
    final plan = await db
        .customSelect(
          'EXPLAIN QUERY PLAN ${statement.sql}',
          variables: [for (final a in statement.args) Variable(a)],
        )
        .get();
    final details = [for (final r in plan) r.read<String>('detail')];
    expect(
      details.where((d) => d.contains('idx_tm_library_queue_order')),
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
