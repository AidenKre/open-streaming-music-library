// How many rows of the edits of whole albums and artists are read to answer
// for one track.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';

void main() {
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
