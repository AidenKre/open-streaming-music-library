// An edit of one track that waits with a sentence of the server can be given
// up, as one in conflict.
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

/// The title this device shows for [uuid].
Future<Object?> _title(EditOutboxHarness h, String uuid) async =>
    (await h.db.readEditableColumns(uuid))['title'];

List<String> _toasts(EditOutboxHarness h) => [
  for (final toast in queuedToasts(h.container)) toast.message,
];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _reasonTests();
  _unreachableTests();
  _whileSentTests();
}

void _reasonTests() {
  test('an edit whose file the server cannot write waits with its reason, and '
      'giving it up shows what the server has and lets the next edit of the '
      'track go', () async {
    final (h, server, id) = await _waiting();
    final [waiting] = await h.outbox.watchWaitingTracks().first;
    expect((waiting.id, waiting.rejectionReason), (id, _sentence));
    server.patches.answerOnce(_unwritable);
    await h.editTrack('a', {'genre': 'Jazz'});
    await h.outbox.flush();
    expect(server.valuesOf('genre')['a'], isNull);

    await h.outbox.giveUpWaiting(id);

    expect(await h.entries(), isEmpty);
    expect(server.valuesOf('genre')['a'], 'Jazz');
    expect(server.valuesOf('title')['a'], 'Noon');
    expect(await _title(h, 'a'), 'Noon');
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
        [for (final e in await h.outbox.watchWaitingTracks().first) e.id],
        [id],
      );
      await h.outbox.giveUpWaiting(batchEntry.id);
      await h.outbox.giveUpWaiting(silent!);

      expect({
        for (final e in await h.entries()) e.id: e.status,
      }, containsPair(batchEntry.id, 'pending'));
      expect(await _title(h, 'c'), 'Two');
    },
  );
}

void _unreachableTests() {
  test('offline, the edit stays as it is and the person is told so', () async {
    final (h, server, id) = await _waiting();
    h.offline = true;

    await h.outbox.giveUpWaiting(id);

    final [entry] = await h.entries();
    expect((entry.status, entry.rejectionReason), ('pending', _sentence));
    expect(await _title(h, 'a'), 'Mine');
    expect(_toasts(h), [unavailableOfflineMessage]);
  });

  test('while the server does not give the track, the edit stays on this '
      'device and the person is told so, and it is given up later', () async {
    final (h, server, id) = await _waiting();
    final answers = server.http.onGetTrack;
    server.http.onGetTrack = (_) => (500, {'detail': 'broken'});

    await h.outbox.giveUpWaiting(id);

    expect(await _title(h, 'a'), 'Mine');
    expect(_toasts(h), [unavailableUntilServerAnswersMessage]);
    server.http.onGetTrack = answers;
    await h.outbox.retryTakeServerResolutions();
    expect(await h.entries(), isEmpty);
    expect(await _title(h, 'a'), 'Noon');
  });
}

void _whileSentTests() {
  test('an edit given up while its request is out does not come back with the '
      'answer', () async {
    final (h, server, id) = await _waiting();
    final held = server.patches.holdOnce();
    final sending = h.outbox.flush();
    await held.arrived;
    final givingUp = h.outbox.giveUpWaiting(id);
    await h.entries();
    await h.entries();

    held.release(_unwritable);
    await sending;
    await givingUp;

    expect(await h.entries(), isEmpty);
  });
}
