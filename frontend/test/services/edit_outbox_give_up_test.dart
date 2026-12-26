// An edit of one track that waits with a sentence of the server can be given
// up, as one in conflict.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/queued_toasts.dart';
import '../helpers/test_database.dart';

const _sentence = 'The server checks this track at its next start.';

final _unwritable = refusal(
  500,
  'master_write_failed',
  _sentence,
  retryable: true,
);

/// An app whose edit of the title and the file of 'a' waits with [_sentence].
Future<(EditOutboxHarness, EditServer, int)> _waiting() async {
  final server = EditServer();
  final h = await EditOutboxHarness.onServer(testDatabase(), server);
  server.patches.answerOnce(_unwritable);
  final id = await h.editTrack('a', {
    'title': 'Mine',
  }, mode: EditWriteMode.dbAndMaster);
  await h.outbox.flush();
  return (h, server, id!);
}

List<String> _toasts(EditOutboxHarness h) => [
  for (final toast in queuedToasts(h.container)) toast.message,
];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _reasonTests();
  _otherDeviceTests();
  _unreachableTests();
  _whileSentTests();
}

void _reasonTests() {
  test('an edit whose file the server cannot write waits with its reason, and '
      'giving it up shows what the server has and lets the next edit of the '
      'track go', () async {
    final (h, server, id) = await _waiting();
    final [waiting] = await h.outbox.watchWaitingTrackEdits().first;
    expect((waiting.id, waiting.rejectionReason), (id, _sentence));
    server.patches.answerOnce(_unwritable);
    await h.editTrack('a', {'genre': 'Jazz'});
    await h.outbox.flush();
    expect(server.valuesOf('genre')['a'], isNull);

    await h.outbox.giveUpWaiting(id);

    expect(await h.entries(), isEmpty);
    expect(server.valuesOf('genre')['a'], 'Jazz');
    expect(server.valuesOf('title')['a'], 'Noon');
    expect(await h.shown('a', 'title'), 'Noon');
    expect(_toasts(h), isEmpty);

    // A batch with a reason is not sent by itself again, so it gets none.
    server.answerOnce(_unwritable);
    final batch = await h.editAll(singles, ['s'], {'genre': 'Jazz'});
    await h.outbox.flush();
    expect((await h.batchEntry(batch)).rejectionReason, isNull);
    await h.outbox.flush();
    expect(await h.entries(), isEmpty);
  });

  test(
    'only the edit of one track that has a reason can be given up',
    () async {
      final (h, server, id) = await _waiting();
      server.patches.answerOnce(_unwritable);
      server.answerOnce(diskFull);
      final batch = await h.editAll(singles, ['s'], {'genre': 'Jazz'});
      server.answerOnce(diskFull);
      server.patches.answerOnce(databaseBusy);
      await h.outbox.flush();
      server.patches.answerOnce(_unwritable);
      final silent = await h.editTrack('c', {'title': 'Two'});
      final batchEntry = await h.batchEntry(batch);
      expect(batchEntry.rejectionReason, isNotNull);

      expect(
        [for (final e in await h.outbox.watchWaitingTrackEdits().first) e.id],
        [id],
      );
      await h.outbox.giveUpWaiting(batchEntry.id);
      await h.outbox.giveUpWaiting(silent!);

      expect({
        for (final e in await h.entries()) e.id: e.status,
      }, containsPair(batchEntry.id, 'pending'));
      expect(await h.shown('c', 'title'), 'Two');
    },
  );
}

void _otherDeviceTests() {
  test('giving up an edit does not send the one behind it over a change of '
      'another device', () async {
    final (h, server, id) = await _waiting();
    await h.editTrack('a', {'genre': 'Jazz'});
    server.change('a', {'genre': 'Rock'});

    await h.outbox.giveUpWaiting(id);

    expect(server.valuesOf('genre')['a'], 'Rock');
    final [behind] = await h.entries();
    expect(behind.status, 'conflicted');
  });

  test('an edit that becomes a conflict before its turn to be given up stays '
      'one, and the edit behind it is not sent', () async {
    final (h, server, id) = await _waiting();
    await h.editTrack('a', {'genre': 'Jazz'});
    server.change('a', {'genre': 'Rock'});
    final held = server.patches.holdOnce();
    final sending = h.outbox.flush();
    await held.arrived;
    final givingUp = h.outbox.giveUpWaiting(id);

    held.release();
    await sending;
    await givingUp;

    expect(server.valuesOf('genre')['a'], 'Rock');
    expect(
      [for (final entry in await h.entries()) entry.status],
      ['conflicted', 'pending'],
    );
  });

  test('the edit behind a given-up one that the server had saved is sent '
      'without a question', () async {
    final (h, server, id) = await _waiting();
    await h.editTrack('a', {'genre': 'Jazz'});
    server.change('a', {'title': 'Mine'});

    await h.outbox.giveUpWaiting(id);

    expect(server.valuesOf('genre')['a'], 'Jazz');
    expect(await h.entries(), isEmpty);
  });
}

void _unreachableTests() {
  test('offline, the edit stays as it is and the person is told so', () async {
    final (h, server, id) = await _waiting();
    h.offline = true;

    await h.outbox.giveUpWaiting(id);

    final [entry] = await h.entries();
    expect((entry.status, entry.rejectionReason), ('pending', _sentence));
    expect(await h.shown('a', 'title'), 'Mine');
    expect(_toasts(h), [unavailableOfflineMessage]);
  });

  for (final isGone in [false, true]) {
    test(
      'while the server does not give the track, the edit stays listed with '
      'its sentence, and it is given up once the server '
      '${isGone ? 'says that the track is gone' : 'answers again'}',
      () async {
        final (h, server, id) = await _waiting();
        final answers = server.http.onGetTrack;
        server.http.onGetTrack = (_) => (500, {'detail': 'broken'});

        await h.outbox.giveUpWaiting(id);

        final [waiting] = await h.outbox.watchWaitingTrackEdits().first;
        expect((waiting.id, waiting.rejectionReason), (id, _sentence));
        expect(await h.shown('a', 'title'), 'Mine');
        expect(_toasts(h), [unavailableUntilServerAnswersMessage]);

        server.http.onGetTrack = isGone
            ? (_) => (404, {'detail': 'Track not found'})
            : answers;
        await h.outbox.giveUpWaiting(id);

        expect(await h.entries(), isEmpty);
        expect([
          for (final row in await h.db.getTrackByUuid('a'))
            row.read<String>('title'),
        ], isGone ? isEmpty : ['Noon']);
      },
    );
  }
}

void _whileSentTests() {
  test('an edit given up during a sync goes at its end, and nobody is told '
      'that the server does not answer', () async {
    final (h, server, id) = await _waiting();
    server.patches.answerOnce(_unwritable);
    final changes = server.http.onChanges;
    late Future<void> givingUp;
    server.http.onChanges = (request) {
      givingUp = h.outbox.giveUpWaiting(id);
      return changes(request);
    };

    await h.sync();
    await givingUp;

    expect(await h.entries(), isEmpty);
    expect(await h.shown('a', 'title'), 'Noon');
    expect(_toasts(h), isEmpty);
  });

  test('an edit given up while its request is out does not come back with the '
      'answer', () async {
    final (h, server, id) = await _waiting();
    final held = server.patches.holdOnce();
    final sending = h.outbox.flush();
    await held.arrived;
    final asked = Completer<void>();
    final answers = server.http.onGetTrack;
    server.http.onGetTrack = (uuid) {
      if (!asked.isCompleted) asked.complete();
      return answers(uuid);
    };
    final givingUp = h.outbox.giveUpWaiting(id);
    await asked.future;
    await h.entries();
    await h.entries();

    held.release(_unwritable);
    await sending;
    await givingUp;

    expect(await h.entries(), isEmpty);
  });
}
