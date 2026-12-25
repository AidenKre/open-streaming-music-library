// A saved edit of many tracks is recorded in a few statements, and the edits
// that wait behind it build on it.

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/library_seed.dart';
import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';

late StatementLog _log;
late AppDatabase _db;
late EditOutboxHarness _h;

void main() {
  setUp(() async {
    _log = StatementLog();
    _db = testDatabase(interceptor: _log);
    _h = await EditOutboxHarness.seeded(_db);
  });

  _statementCountTests();
  _revisionTests();
}

const _large = AlbumScope(artistId: 8, albumId: 20);

/// How many statements it takes to record that an edit of [count] tracks was
/// saved, while another edit waits for all of them.
Future<int> _statementsToSettle(int count) async {
  final uuids = [for (var i = 0; i < count; i++) 'of-$count-$i'];
  await seedLibrary(_db, [
    for (final uuid in uuids)
      SeedTrack(
        uuid: uuid,
        title: uuid,
        artistId: 8,
        artist: 'Choir',
        albumId: 20,
        album: 'Large',
      ),
  ]);
  final saved = await _h.editAll(_large, uuids, {'genre': 'Jazz'});
  final waiting = await _h.editAll(_large, uuids, {'date': '1999'});
  final entry = await _h.batchEntry(saved);
  _log.statements.clear();
  await _db.settleSavedBatch(entry.id, {for (final uuid in uuids) uuid: 5});
  final statements = _log.statements.length;

  expect(await _h.revisionsOf(waiting), {
    for (final uuid in uuids) uuid: (5, null),
  });
  await _db.deleteEdit((await _h.batchEntry(waiting)).id);
  return statements;
}

void _statementCountTests() {
  test('a saved edit of 200 tracks, and one of more ids than a statement '
      'binds, is recorded in as many statements as one of 20', () async {
    final few = await _statementsToSettle(20);
    expect(await _statementsToSettle(200), few);
    expect(await _statementsToSettle(1100), few);
  });
}

void _revisionTests() {
  test('each saved track gets its own revision in one statement, for its '
      'download and the edits behind it too', () async {
    await markDownloaded(_db, 'a');
    await markDownloaded(_db, 'b');
    await _db.setRevision('b', 2);
    final before = await _h.editAll(otherAlbum, ['c'], {'genre': 'Folk'});
    final saved = await _h.editAll(
      theBand,
      ['b', 'a', 'c'],
      {'genre': 'Jazz'},
      revisions: {'b': 2},
    );
    await _h.editTrack('c', {'title': 'Later'});
    // A sync has brought this edit a newer version of b.
    final behind = await _h.editAll(
      firstAlbum,
      ['b', 'a'],
      {'genre': 'Rock'},
      revisions: {'b': 20},
    );
    await _db.recordOwnEditRevision('s', 2, currentAsOf: 1);
    final entry = await _h.batchEntry(saved);
    _log.statements.clear();

    // The edit does not know on which version of s it was made.
    await _db.settleSavedBatch(entry.id, {'b': 7, 'a': 5, 'c': 9, 's': 4});

    expect(
      _log.statements.where((sql) => sql.startsWith('UPDATE tracks SET')),
      hasLength(1),
    );
    expect(await _h.track('a'), (revision: 5, staleDownload: false));
    // It was out of date before the edit.
    expect(await _h.track('b'), (revision: 7, staleDownload: true));
    expect(await _h.track('c'), (revision: 9, staleDownload: false));
    final unknownStart = await (_db.select(
      _db.tracks,
    )..where((t) => t.uuidId.equals('s'))).getSingle();
    expect(unknownStart.revision, 4);
    expect((unknownStart.ownEditsFrom, unknownStart.ownEditsTo), (1, 2));
    final later = (await _h.entries()).singleWhere((e) => e.uuidId == 'c');
    expect(later.baseRevision, 9);
    expect(await _h.revisionsOf(behind), {'b': (20, null), 'a': (5, null)});
    expect(await _h.revisionsOf(before), {'c': (1, null)});
  });
}
