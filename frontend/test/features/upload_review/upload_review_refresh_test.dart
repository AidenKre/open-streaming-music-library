// What reads the files again, what syncs the library, and what neither may
// take from the screen.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/providers/providers.dart' show TrackSyncState;

import '../../helpers/queued_toasts.dart';
import 'upload_review_harness.dart';

void main() {
  _refreshTests();
  _heldSyncTests();
  _readAgainTests();
}

Future<UploadReviewHarness> _editedSecondFile() async {
  final h = UploadReviewHarness(files: [file('u3'), file('u2'), file('u1')]);
  await h.opens();
  h.commands.pressNext();
  await h.showsFile('u2');
  h.commands
    ..changeTag('title', 'New')
    ..setWritesTags(writesTags: true);
  return h;
}

void _refreshTests() {
  test('refresh syncs the library, then reads the files again; however the '
      'sync ends, the file, its edits and the position stay', () async {
    final ends = <void Function(Completer<SyncLine?> sync)>[
      (sync) => sync.complete(const NoSyncLine()),
      (sync) => sync.complete(const SyncFailedLine()),
      (sync) => sync.complete(const SyncRefusedLine('Repair the library.')),
      (sync) => sync.complete(null),
      (sync) => sync.completeError(noConnection),
    ];
    for (final end in ends) {
      final h = await _editedSecondFile();
      expect(h.sync.userSyncs, isEmpty);
      unawaited(h.commands.pressRefresh());
      unawaited(h.commands.pressRefresh());
      h.review.snap = [...h.review.snap, file('u0')];
      final before = h.state;
      expect(before.positionText, 'File 2 of 3');

      end(h.sync.userSyncs.single);
      final after = await h.shows(
        (state) => state.positionText != 'File 2 of 3',
      );
      expect(after.positionText, 'File 2 of 4');
      expect((after.file, after.edit), (before.file, before.edit));
      expect(after.tagWriting.isOn, isTrue);
      expect(after.status, const ReadyStatus());
    }
  });

  test('the line of the sync stands beside the file, and a refresh that '
      'cannot read the files says so', () async {
    final h = await _editedSecondFile();
    h.sync.set(const TrackSyncState(library: SyncFailedLine()));
    final state = await h.shows((state) => state.syncLine.isFailure);
    expect((h.fileOnScreen, state.status), ('u2', const ReadyStatus()));

    h.review.snapshotError = noConnection;
    unawaited(h.commands.pressRefresh());
    h.sync.userSyncs.single.complete(null);
    final failed = await h.shows((state) => state.notice != null);
    expect(failed.notice, "Can't reach your server right now.");
    expect((h.fileOnScreen, failed.status), ('u2', const ReadyStatus()));
    expect(failed.edit.toPayload(), {'title': 'New'});
    expect(queuedToasts(h.container), [ToastMessage(SyncFailedLine.sentence)]);
  });

  test('offline the refresh button is off', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    expect((await h.opens()).canRefresh, isTrue);
    h.offline.set(true);
    await h.shows((state) => !state.canRefresh);
    unawaited(h.commands.pressRefresh());
    expect(h.sync.userSyncs, isEmpty);
  });
}

void _readAgainTests() {
  test('coming back to the page reads the files again without a sync, and a '
      'failure is not told', () async {
    final h = await _editedSecondFile();
    h.review.snap = [file('u0'), ...h.review.snap];
    h.cover();
    h.uncover();
    final state = await h.shows((state) => state.positionText == 'File 3 of 4');
    expect((h.fileOnScreen, state.edit.isNotEmpty), ('u2', true));
    expect(state.tagWriting.isOn, isTrue);

    h.review.snapshotError = noConnection;
    h.cover();
    h.uncover();
    await h.review.snapshotsAsked(3);
    h.commands.pressNext();
    await h.showsFile('u1');
    expect((h.state.notice, h.state.status), (null, const ReadyStatus()));
    expect(h.sync.userSyncs, isEmpty);
  });

  test('a read that began earlier does not undo a later one', () async {
    final h = await _editedSecondFile();
    final slow = h.review.snapshotGate = Completer();
    h.commands.pressShowNewFiles();
    h.review.snapshotGate = null;
    h.review.snap = [...h.review.snap, file('u0')];
    h.commands.pressShowNewFiles();
    await h.shows((state) => state.positionText == 'File 2 of 4');
    slow.complete();
    await slow.future;
    await h.container.pump();
    expect(h.state.positionText, 'File 2 of 4');
  });

  test('when the file on screen is gone, the one in its place is shown '
      'without its switch', () async {
    final h = await _editedSecondFile();
    h.review.snap = [file('u3'), file('u1')];
    h.commands.pressShowNewFiles();
    final state = await h.showsFile('u1');
    expect(state.positionText, 'File 2 of 2');
    expect((state.edit.isEmpty, state.tagWriting.isOn), (true, false));
  });
}

void _heldSyncTests() {
  for (final (how, end) in <(String, void Function(Completer<SyncLine?>))>[
    ('well', (sync) => sync.complete(const NoSyncLine())),
    ('with a failure', (sync) => sync.complete(const SyncFailedLine())),
    ('with an error', (sync) => sync.completeError(StateError('no server'))),
  ]) {
    test('a refresh is over once its sync has ended $how, and a second press '
        'starts none', () async {
      final h = await _editedSecondFile();
      final ended = <String>[];
      final presses = [
        for (final press in ['first', 'second'])
          h.commands.pressRefresh().then((_) => ended.add(press)),
      ];
      await h.container.pump();
      expect(h.sync.userSyncs, hasLength(1));
      expect(ended, isEmpty);

      end(h.sync.userSyncs.single);
      await Future.wait(presses);
      expect(ended, ['first', 'second']);

      final next = h.commands.pressRefresh();
      expect(h.sync.userSyncs, hasLength(2));
      h.sync.userSyncs.last.complete(const NoSyncLine());
      await next;
    });
  }
}
