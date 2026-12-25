// Who reads the waiting edits, with an edit of a whole album or artist among
// them: it is one edit to every one of them.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/ui/edit_controller.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

void main() {
  late EditOutboxHarness h;
  setUp(() async => h = await EditOutboxHarness.seeded(testDatabase()));

  Future<void> set(String batchId, PendingEditsCompanion state) => (h.db.update(
    h.db.pendingEdits,
  )..where((t) => t.batchId.equals(batchId))).write(state);

  _countTests(() => h, set);
  _deletedTrackTests(() => h, set);
}

typedef _SetState =
    Future<void> Function(String batchId, PendingEditsCompanion);

void _countTests(EditOutboxHarness Function() harness, _SetState set) {
  test('a batch of several tracks counts as one edit, waiting, in conflict or '
      'rejected, and is one unsent edit in the warning', () async {
    final h = harness();
    final id = await h.editAll(firstAlbum, ['a', 'b'], {'genre': 'Jazz'});
    expect(await h.outbox.pendingLossSummary(), '1 unsent metadata edit');
    for (final (status, counts) in [
      ('pending', (pending: 1, conflicted: 0, rejected: 0)),
      ('conflicted', (pending: 0, conflicted: 1, rejected: 0)),
      ('rejected', (pending: 0, conflicted: 0, rejected: 1)),
    ]) {
      await set(id, PendingEditsCompanion(status: Value(status)));
      expect(await h.db.pendingEditCounts(), counts);
    }
  });

  test('each track of a batch has a waiting edit, which writes the files when '
      'any of its edits does', () async {
    final h = harness();
    await h.editAll(
      firstAlbum,
      ['a', 'b'],
      {'genre': 'Jazz'},
      mode: EditWriteMode.dbAndMaster,
    );
    await h.editAll(theBand, ['a', 'c'], {'year': 2000});
    expect(await h.db.pendingWriteMode('a'), 'db_and_master');
    expect(await h.db.pendingWriteMode('c'), 'db_only');
    expect(await h.db.pendingWriteMode('s'), isNull);
    expect(await h.outbox.hasPendingMasterWrite('b'), isTrue);
    await h.editAll(
      theBand,
      ['c'],
      {'year': 2001},
      mode: EditWriteMode.dbAndMaster,
    );
    expect(await h.db.pendingWriteMode('c'), 'db_and_master');

    await h.db
        .update(h.db.pendingEdits)
        .write(const PendingEditsCompanion(status: Value('rejected')));
    expect(await h.db.pendingWriteMode('a'), isNull);
  });

  test('the sentence a batch waits with is shown once', () async {
    final h = harness();
    final id = await h.editAll(firstAlbum, ['a', 'b'], {'genre': 'Jazz'});
    await set(id, const PendingEditsCompanion(rejectionReason: Value('Full.')));
    expect(await h.outbox.watchSentences(PendingEditStatus.pending).first, [
      'Full.',
    ]);
  });

  test('a batch in conflict or rejected is one entry under the name its album '
      'or artist had, and a dismissed one is gone', () async {
    final h = harness();
    final album = await h.editAll(firstAlbum, ['a', 'b'], {'album': 'Sunrise'});
    final artist = await h.editAll(theBand, ['a', 'c'], {'artist': 'Quintet'});
    await h.editTrack('s', {'title': 'Waits'});
    await set(album, const PendingEditsCompanion(status: Value('conflicted')));
    await set(
      artist,
      const PendingEditsCompanion(
        status: Value('rejected'),
        rejectionReason: Value('Locked.'),
      ),
    );

    final c = h.container;
    final conflicts = await readTestProvider(c, conflictedEditIssuesProvider);
    expect([for (final i in conflicts) i.name], ['Morning — The Band']);
    final rejected = await readTestProvider(c, rejectedEditIssuesProvider);
    expect(
      [for (final i in rejected) (i.name, i.rejectionReason)],
      [('The Band', 'Locked.')],
    );

    await h.outbox.dismissRejected(rejected.single.entryId);
    expect(
      [for (final e in await h.entries()) e.uuidId ?? e.batchId],
      [album, 's'],
    );
    expect(await h.db.select(h.db.pendingBatchTracks).get(), hasLength(2));
  });

  test(
    'dismissing one of two rejected edits of a track keeps the other',
    () async {
      final h = harness();
      await h.editTrack('a', {'title': 'One'});
      await h.editAll(firstAlbum, ['a'], {'genre': 'Jazz'});
      await h.editTrack('a', {'title': 'Two'});
      await h.db
          .update(h.db.pendingEdits)
          .write(const PendingEditsCompanion(status: Value('rejected')));
      final [first, _, last] = await h.entries();
      await h.outbox.dismissRejected(last.id);
      expect([for (final e in await h.entries()) e.id], contains(first.id));
      expect(await h.entries(), hasLength(2));
    },
  );
}

void _deletedTrackTests(EditOutboxHarness Function() harness, _SetState set) {
  /// (status, reason) and the tracks of the batch.
  Future<((String, String?), Set<String>)> stateOf(String batchId) async {
    final h = harness();
    final entry = await h.batchEntry(batchId);
    final tracks = await h.db.select(h.db.pendingBatchTracks).get();
    return (
      (entry.status, entry.rejectionReason),
      {
        for (final t in tracks)
          if (t.editId == entry.id) t.uuidId,
      },
    );
  }

  for (final status in ['pending', 'conflicted']) {
    test('a deleted track leaves a $status batch, and the last one takes the '
        'batch back as rejected', () async {
      final h = harness();
      final id = await h.editAll(firstAlbum, ['a', 'b'], {'album': 'Sunrise'});
      await set(id, PendingEditsCompanion(status: Value(status)));

      await h.db.rejectUnsentEditsOfDeletedTracks(['b', 'c']);
      var (state, tracks) = await stateOf(id);
      expect(state, (status, null));
      expect(tracks, {'a'});
      expect((await h.albumRows())[3], ('Sunrise', 1970));

      await h.db.rejectUnsentEditsOfDeletedTracks(['a']);
      (state, tracks) = await stateOf(id);
      expect(state, (
        'rejected',
        'The album or one of its tracks is no longer on the server.',
      ));
      expect(tracks, isEmpty);
      expect((await h.albumRows())[3], ('Morning', 1970));
    });
  }

  test('a batch that is being sent, and one already rejected, stay as they '
      'are', () async {
    final h = harness();
    final sent = await h.editAll(firstAlbum, ['a'], {'genre': 'Jazz'});
    final refused = await h.editAll(firstAlbum, ['a'], {'genre': 'Folk'});
    await set(sent, const PendingEditsCompanion(sent: Value(true)));
    await set(
      refused,
      const PendingEditsCompanion(
        status: Value('rejected'),
        rejectionReason: Value('Locked.'),
      ),
    );

    await h.db.rejectUnsentEditsOfDeletedTracks(['a']);

    var (state, tracks) = await stateOf(sent);
    expect(state, ('pending', null));
    expect(tracks, {'a'});
    (state, tracks) = await stateOf(refused);
    expect(state, ('rejected', 'Locked.'));
    expect(tracks, {'a'});
  });
}
