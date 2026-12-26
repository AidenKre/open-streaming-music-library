// What the app says when a person asked for the files of tracks to be changed
// too and the server could only change its library.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/edit_outbox_harness.dart';
import '../../helpers/edit_server.dart';
import '../../helpers/queued_toasts.dart';
import '../../helpers/test_database.dart';

void main() {
  late EditServer server;
  late EditOutboxHarness h;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    server = EditServer();
    h = await EditOutboxHarness.onServer(testDatabase(), server);
  });

  _toldTests(() => h, () => server);
  _untoldTests(() => h, () => server);
}

typedef _App = EditOutboxHarness Function();
typedef _Server = EditServer Function();

Future<void> _editFile(
  EditOutboxHarness h,
  String uuid,
  Map<String, Object?> values,
) => h.editTrack(uuid, values, mode: EditWriteMode.dbAndMaster);

/// The texts of the toasts, once there are [count].
Future<List<String>> _toasts(EditOutboxHarness h, int count) async {
  final there = Completer<void>();
  final listener = h.container.listen(effectsQueueProvider, (_, queue) {
    if (queue.length >= count && !there.isCompleted) there.complete();
  }, fireImmediately: true);
  await there.future;
  listener.close();
  return [for (final toast in queuedToasts(h.container)) toast.message];
}

void _toldTests(_App app, _Server on) {
  test('edits whose files the server cannot change are told in one message for '
      'all that were sent in one go, by name when it is one track', () async {
    final (h, server) = (app(), on());
    for (final track in server.tracks.values) {
      track.codec = 'wav';
    }
    await _editFile(h, 'a', {'title': 'High noon'});
    await h.outbox.flush();
    const one =
        'The file of High noon was not changed. The edit is saved in the '
        'library only.';
    expect(await _toasts(h, 1), [one]);

    await _editFile(h, 'c', {'genre': 'Jazz'});
    await _editFile(h, 'b', {'genre': 'Jazz'});
    await h.editTrack('s', {'genre': 'Jazz'});
    await _editFile(h, 'a', {'genre': 'Jazz'});
    await h.outbox.flush();
    const three =
        'The files of 3 tracks were not changed. The edits are saved in the '
        'library only.';
    expect(await _toasts(h, 2), [one, three]);

    await _editFile(h, 'b', {'title': null});
    await h.outbox.flush();
    expect(await _toasts(h, 3), [
      one,
      three,
      'The file of a track was not changed. The edit is saved in the library '
          'only.',
    ]);
  });
}

void _untoldTests(_App app, _Server on) {
  test('nothing is said of a file that is written, now or later, of an edit of '
      'the library alone, or when the server does not say', () async {
    final (h, server) = (app(), on());
    server.writtenLater.add('a');
    await _editFile(h, 'a', {'title': 'Later'});
    await h.outbox.flush();
    await _editFile(h, 'b', {'title': 'Now'});
    await h.outbox.flush();
    server.tracks['c']!.codec = 'wav';
    await h.editTrack('c', {'title': 'Library'});
    await h.outbox.flush();
    server.patches.answerOnce((
      200,
      {'uuid_id': 's', 'revision': 9, 'master_written': false},
    ));
    await _editFile(h, 's', {'title': 'Not said'});
    await h.outbox.flush();
    expect(await h.entries(), isEmpty);

    // Told, so all before it would have been.
    await _editFile(h, 'c', {'title': 'Dusk again'});
    await h.outbox.flush();
    expect(await _toasts(h, 1), [
      'The file of Dusk again was not changed. The edit is saved in the '
          'library only.',
    ]);
  });
}
