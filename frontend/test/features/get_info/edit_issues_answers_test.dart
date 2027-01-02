// What each answer to an edit that needs the person does to it, here and on
// the server.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/models/edit_issue.dart';
import 'package:frontend/models/library_scope.dart';

import '../../helpers/edit_outbox_harness.dart';
import '../../helpers/edit_server.dart';
import '../../helpers/run_async_until.dart';
import 'edit_issues_harness.dart';

void main() {
  _trackConflictTests();
  _collectionConflictTests();
  _mergeTests();
  _rejectedTests();
  _unsavedTests();
  _blockedServerTests();
  _failureTests();
}

void _trackConflictTests() {
  test(
    "Keep mine sends the edit again on top of the server's version",
    () async {
      final h = await EditIssuesHarness.create();
      await h.conflictOnTrack();
      final asked = (await h.open(count: 1)).asked!;
      h.commands.pressKeepMine(asked.entryId);
      await h.isDone();
      await turnsUntil(() => h.server.patched.length == 2, reason: 'the edit');
      expect(h.server.patched, [('a', 1), ('a', 2)]);
      expect(h.server.valuesOf('title')['a'], 'Midday');
      expect(h.server.valuesOf('genre')['a'], 'Theirs');
    },
  );

  test('Take server drops the edit and shows what the server has', () async {
    final h = await EditIssuesHarness.create();
    await h.conflictOnTrack();
    final asked = (await h.open(count: 1)).asked!;
    h.commands.pressTakeServer(asked.entryId);
    await h.isDone();
    await _untilQueueIsEmpty(h);
    expect(h.server.patched, hasLength(1));
    expect(await h.app.shown('a', 'title'), 'Noon');
    expect(await h.app.shown('a', 'genre'), 'Theirs');
  });

  for (final (name, press) in [
    ('Decide later', (EditIssuesHarness h) => h.commands.pressDecideLater()),
    ('closing the sheet', (EditIssuesHarness h) => h.commands.close()),
  ]) {
    test('$name leaves the edit in conflict and sends nothing', () async {
      final h = await EditIssuesHarness.create();
      await h.conflictOnTrack();
      await h.open(count: 1);
      final before = await h.app.entries();
      press(h);
      expect(h.state.isOpen, isFalse);
      await pumpEventQueue();
      expect(await h.app.entries(), before);
      expect(h.server.patched, hasLength(1));
      expect(await h.app.shown('a', 'title'), 'Midday');
    });
  }
}

Future<void> _untilQueueIsEmpty(EditIssuesHarness h) async {
  var isEmpty = false;
  final entries = h.app.db.select(h.app.db.pendingEdits).watch();
  final open = entries.listen((rows) => isEmpty = rows.isEmpty);
  addTearDown(open.cancel);
  await turnsUntil(() => isEmpty, reason: 'the queue to be empty');
}

void _collectionConflictTests() {
  for (final (what, target, tracks, name) in [
    ('an album', firstAlbum as CollectionScope, ['a', 'b'], 'Morning'),
    ('an artist', theBand, ['a', 'b', 'c', 's'], 'The Band'),
  ]) {
    Future<EditIssuesHarness> inConflict() async {
      final h = await EditIssuesHarness.create();
      await h.app.editAll(target, tracks, {'genre': 'Mine'});
      h.server.change('b', {'genre': 'Theirs'});
      await h.app.outbox.flush();
      return h;
    }

    test('$what in conflict is answered as one: Keep mine saves it on every '
        'track', () async {
      final h = await inConflict();
      final asked = (await h.open(count: 1)).asked! as EditConflict;
      expect((asked.name, asked.trackCount), (name, tracks.length));
      expect(asked.changedTracks, ['Dawn']);
      h.commands.pressKeepMine(asked.entryId);
      await h.isDone();
      await turnsUntil(() => h.server.saved.isNotEmpty, reason: 'the save');
      final genres = h.server.valuesOf('genre');
      expect({for (final uuid in tracks) genres[uuid]}, {'Mine'});
    });

    test('$what in conflict is answered as one: Take server drops it on every '
        'track', () async {
      final h = await inConflict();
      h.commands.pressTakeServer((await h.open(count: 1)).asked!.entryId);
      await h.isDone();
      await _untilQueueIsEmpty(h);
      expect(h.server.saved, isEmpty);
      expect(await h.app.shownOnAll('genre'), {
        'a': null,
        'b': 'Theirs',
        'c': null,
        's': null,
      });
    });
  }
}

void _mergeTests() {
  Future<(EditIssuesHarness, String)> asking() async {
    final h = await EditIssuesHarness.create();
    final id = await h.app.renameThatAsks(h.server);
    return (h, id);
  }

  test('a rename that asks to merge is no conflict with the server: Keep mine '
      'and Take server do nothing to it, and Merge merges the two', () async {
    final (h, id) = await asking();
    final asked = (await h.open(count: 1)).asked!;
    expect(asked, isA<MergeQuestion>());
    h.commands
      ..pressKeepMine(asked.entryId)
      ..pressTakeServer(asked.entryId);
    await pumpEventQueue();
    expect((await h.app.batchEntry(id)).status, 'conflicted');

    await h.shows((state) => state.merge is MergeRead, 'what the merge does');
    h.commands.pressMerge();
    await h.isDone();
    await turnsUntil(() => h.server.merges.isNotEmpty, reason: 'the merge');
    expect(h.server.merges, [(id: id, into: 3)]);
  });

  test('discarding the rename gives the artist the old name back', () async {
    final (h, _) = await asking();
    await h.open(count: 1);
    h.commands.pressDiscardRename();
    await h.isDone();
    await _untilQueueIsEmpty(h);
    expect(h.server.merges, isEmpty);
    expect(await h.app.artists(), {3: 'Nonet', 7: 'The Band'});
  });

  test('in a list the merge is only offered once its question is shown, with '
      'what it does, and Decide later goes back to the list', () async {
    final (h, id) = await asking();
    // Of the other artist, so that it does not wait behind the rename.
    final revision = h.server.tracks['x']!.revision;
    await h.app.editTrack('x', {'title': 'Ten'}, baseRevision: revision);
    h.server.change('x', {'genre': 'Theirs'});
    await h.app.outbox.flush();
    await h.open(count: 2);
    expect(h.state.asked, isNull);
    h.commands.pressMerge();
    await pumpEventQueue();
    expect((await h.app.batchEntry(id)).status, 'conflicted');

    final question = h.state.issues.whereType<MergeQuestion>().single;
    final other = h.state.issues.whereType<EditConflict>().single;
    h.commands.pressReview(other.entryId);
    expect(h.state.asked, isNull);
    h.commands.pressReview(question.entryId);
    expect(h.state.asked, question);
    final merge =
        (await h.shows(
              (state) => state.merge is MergeRead,
              'what the merge does',
            )).merge!
            as MergeRead;
    expect((merge.preview.intoName, merge.preview.changedTracks), ('Nonet', 4));

    h.commands.pressDecideLater();
    expect(h.state.asked, isNull);
    expect(h.state.merge, isNull);
    expect(h.state.isOpen, isTrue);
    expect(h.state.issues, hasLength(2));
  });
}

void _rejectedTests() {
  test('a rejected album edit is one entry, and Dismiss removes all of '
      'it', () async {
    final h = await EditIssuesHarness.create();
    await h.app.editAll(firstAlbum, ['a', 'b'], {'genre': 'Mine'});
    h.server.answerOnce((422, {'detail': 'Locked.'}));
    await h.app.outbox.flush();
    final issue = (await h.open(count: 1)).issues.single as RejectedEdit;
    expect((issue.name, issue.trackCount), ('Morning', 2));
    expect(issue.reason, 'Locked.');
    expect(h.state.asked, isNull, reason: 'it asks nothing');

    h.commands.pressDismiss(issue.entryId);
    await h.isDone();
    expect(await h.app.entries(), isEmpty);
    final db = h.app.db;
    expect(await db.select(db.pendingBatchTracks).get(), isEmpty);
  });
}

void _unsavedTests() {
  test("an edit kept with the server's sentence is sent again once per press "
      'of Try again, and is marked meanwhile', () async {
    final h = await EditIssuesHarness.create();
    await h.app.editAll(firstAlbum, ['a', 'b'], {'genre': 'Mine'});
    h.server.answerOnce(diskFull);
    await h.app.outbox.flush();
    final issue = (await h.open(count: 1)).issues.single as UnsavedEdit;
    expect(issue.sentence, 'Not enough space. Nothing was changed.');
    expect(h.state.asked, isNull);
    expect(h.state.sending, isEmpty);

    final held = h.server.holdOnce();
    h.commands
      ..pressTryAgain(issue.entryId)
      ..pressTryAgain(issue.entryId);
    await held.arrived;
    expect(h.state.sending, {issue.entryId});
    held.release(diskFull);
    await h.shows((state) => state.sending.isEmpty, 'the answer');
    expect(h.server.batches, hasLength(2));
    expect(h.state.issues, [issue]);
    expect(h.messages, isEmpty, reason: 'the row says why');

    h.commands.pressTryAgain(issue.entryId);
    await h.isDone();
    expect(h.server.batches, hasLength(3));
    expect(h.state.sending, isEmpty);
  });

  for (final (what, fail) in [
    ('a lost connection', (EditServer s) => s.loseAnswerOnce(saved: false)),
    ('a gateway that fails', (EditServer s) => s.answerOnce((502, 'Bad'))),
  ]) {
    test('Try again that ends in $what says that the edit could not be '
        'sent', () async {
      final h = await EditIssuesHarness.create();
      await h.app.editAll(firstAlbum, ['a', 'b'], {'genre': 'Mine'});
      h.server.answerOnce(diskFull);
      await h.app.outbox.flush();
      final issue = (await h.open(count: 1)).issues.single;

      fail(h.server);
      h.commands.pressTryAgain(issue.entryId);
      await turnsUntil(() => h.messages.isNotEmpty, reason: 'a message');
      expect(h.messages, ["Couldn't send the edit. Try again."]);
      expect(h.state.sending, isEmpty);
      expect(h.state.issues, [issue]);
    });
  }

  test('Try again of a track ends with its own answer, while the edit of an '
      'album is still being sent', () async {
    final h = await EditIssuesHarness.create();
    h.server.patches.answerOnce(diskFull);
    await h.app.editTrack('a', {'title': 'Midday'});
    await h.app.outbox.flush();
    final issue = (await h.open(count: 1)).issues.single as UnsavedEdit;

    final album = h.server.holdOnce();
    await h.app.editAll(otherAlbum, ['c'], {'genre': 'Jazz'});
    h.server.patches.answerOnce(diskFull);
    h.commands.pressTryAgain(issue.entryId);
    await album.arrived;
    await h.shows((state) => state.sending.isEmpty, 'the answer');
    expect(h.messages, isEmpty);
    expect(h.server.patched, hasLength(2));
    album.release();
  });

  test('offline nothing can be sent again, and the state says why', () async {
    final h = await EditIssuesHarness.create();
    await h.app.editAll(firstAlbum, ['a', 'b'], {'genre': 'Mine'});
    h.server.answerOnce(diskFull);
    await h.app.outbox.flush();
    final issue = (await h.open(count: 1)).issues.single;
    expect(h.state.sendOffReason, isNull);

    h.app.offline = true;
    expect(h.state.sendOffReason, 'Unavailable while offline');
    h.commands.pressTryAgain(issue.entryId);
    expect(h.state.sending, isEmpty);
  });
}

void _blockedServerTests() {
  test('while the server does not answer nothing can be sent again, and the '
      'state says why', () async {
    final h = await EditIssuesHarness.create(isServerBlocked: true);
    await h.app.editAll(firstAlbum, ['a', 'b'], {'genre': 'Mine'});
    h.server.answerOnce(diskFull);
    await h.app.outbox.flush();
    final issue = (await h.open(count: 1)).issues.single;
    expect(h.state.sendOffReason, 'Unavailable until the server answers');
    h.commands.pressTryAgain(issue.entryId);
    expect(h.state.sending, isEmpty);
  });
}

void _failureTests() {
  test('an answer that this device cannot store is told, and the edit stays '
      'listed', () async {
    final h = await EditIssuesHarness.create();
    await h.conflictOnTrack();
    final asked = (await h.open(count: 1)).asked!;
    await h.app.db.customStatement(
      'CREATE TRIGGER full_disk BEFORE UPDATE ON pending_edits '
      "BEGIN SELECT RAISE(ABORT, 'disk full'); END",
    );
    h.commands.pressKeepMine(asked.entryId);
    await turnsUntil(() => h.messages.isNotEmpty, reason: 'a message');
    expect(h.messages, ["Couldn't save your answer. Try again."]);
    expect(h.state.asked, asked);
  });
}
