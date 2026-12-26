// How many rows of the edits of whole albums and artists are read to answer
// for one track.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/library_seed.dart';
import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';

void main() {
  _batchRowTests();
  _filteredReadTests();
}

void _batchRowTests() {
  late RowCounter counter;
  late EditOutboxHarness h;
  setUp(() async {
    counter = RowCounter(where: (sql) => sql.contains('pending_batch_tracks'));
    h = await EditOutboxHarness.seeded(testDatabase(interceptor: counter));
  });

  test('finishing one track of an edit reads at most one row of its '
      'list', () async {
    final id = await h.editAll(theBand, ['a', 'b', 'c', 's'], {'year': 2001});
    await h.db
        .update(h.db.pendingEdits)
        .write(
          const PendingEditsCompanion(
            status: Value(PendingEditStatus.takeServer),
          ),
        );
    final entryId = (await h.batchEntry(id)).id;
    counter.counting = true;
    expect(await h.db.finishTakeServer(entryId, {'a'}), isFalse);
    expect(counter.rows, lessThanOrEqualTo(1));
    counter.counting = false;
    expect((await h.revisionsOf(id)).keys, unorderedEquals(['b', 'c', 's']));
  });

  test('taking back an edit reads the later edits of its own track '
      'only', () async {
    await h.editTrack('a', {'genre': 'Jazz'});
    await h.editAll(theBand, ['b', 'c', 's'], {'genre': 'Folk'});
    await h.editAll(firstAlbum, ['a', 'b'], {'genre': 'Rock'});
    final [first, _, last] = await h.entries();
    counter.counting = true;
    await h.db.rejectEdit(first.id, 'Refused.');
    expect(counter.rows, 2, reason: "the edit's own row and the later one");
    counter.counting = false;

    await h.db.rejectEdit(last.id, 'Refused.');
    expect(await h.shown('a', 'genre'), isNull);
    expect(await h.shown('b', 'genre'), 'Folk');
  });
}

void _filteredReadTests() {
  test('finishing one track of an edit reads of its tracks and of the later '
      'edits only that one', () async {
    // The read of what an edit and the edits after it did to their tracks.
    final counter = RowCounter(
      where: (sql) => sql.contains('original_values_json IS NOT NULL AND uuid'),
    );
    final h = await EditOutboxHarness.seeded(
      testDatabase(interceptor: counter),
    );
    const tracks = ['a', 'b', 'c', 's'];
    final first = await h.editAll(theBand, tracks, {'year': 2001});
    await h.editAll(theBand, tracks, {'genre': 'Jazz'});
    final entryId = (await h.batchEntry(first)).id;
    await (h.db.update(
      h.db.pendingEdits,
    )..where((t) => t.id.equals(entryId))).write(
      const PendingEditsCompanion(status: Value(PendingEditStatus.takeServer)),
    );

    counter.counting = true;
    await h.db.finishTakeServer(entryId, {'a'});

    expect(counter.rows, 2, reason: "the edit's own row and the later one");
  });

  test('the artist who has a name is found without reading the other '
      'artists', () async {
    final counter = RowCounter(where: (sql) => sql.contains('"artists"'));
    final h = await EditOutboxHarness.seeded(
      testDatabase(interceptor: counter),
    );
    await seedLibrary(h.db, [
      for (var i = 1; i <= 5; i++)
        placedTrack('x$i', (20 + i, 'Other $i'), (30 + i, 'Album $i')),
      placedTrack('q', (4, 'Quintet'), (1, 'Yard')),
    ]);

    counter.counting = true;
    final merge = await h.db.artistMergeOf(7, 'QUINTET');

    expect(merge?.into.id, 4);
    expect(counter.rows, 2, reason: 'the renamed artist and the one found');
  });
}
