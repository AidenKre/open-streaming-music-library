// What the app says when a person asked for the files of tracks to be changed
// too and the server could only change its library.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/services/batch_edit_follower.dart';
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
  _albumTests(() => h, () => server);
  _filesLeftTests(() => h, () => server);
  _backgroundTests(() => h, () => server);
  _keptFileTests(() => h, () => server);
  _lostAnswerTests(() => h, () => server);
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

const _twoFiles =
    'The files of 2 tracks were not changed. The edits are saved in the '
    'library only.';

/// Makes [wav] WAV files, which this device then knows.
Future<void> _makeWav(
  EditOutboxHarness h,
  EditServer server,
  List<String> wav,
) async {
  for (final uuid in wav) {
    server.tracks[uuid]!.codec = 'wav';
  }
  await h.sync();
  await h.outbox.sendBatches(); // the sync leaves its own running
}

Future<String> _editBand(
  EditOutboxHarness h,
  Map<String, Object?> values, {
  EditWriteMode mode = EditWriteMode.dbAndMaster,
}) async => h.editAll(
  theBand,
  ['s', 'c', 'b', 'a'],
  values,
  mode: mode,
  revisions: {
    for (final uuid in ['s', 'c', 'b', 'a'])
      uuid: (await h.track(uuid)).revision!,
  },
);

/// What was said until now, once every question about a batch is answered.
Future<List<String>> _saidByNow(EditOutboxHarness h) async {
  await h.outbox.sendBatches();
  await h.outbox.flush(); // the end of a batch leaves its own running
  return [for (final toast in queuedToasts(h.container)) toast.message];
}

void _albumTests(_App app, _Server on) {
  test('an edit of an album of WAV files is told in one message with the '
      'number of files, by name when it is one, and not when it was for the '
      'library alone', () async {
    final (h, server) = (app(), on());
    await _makeWav(h, server, ['a', 'b', 'c']);
    Future<void> edit(AlbumScope album, List<String> tracks) => h.editAll(
      album,
      tracks,
      {'genre': 'Jazz'},
      mode: EditWriteMode.dbAndMaster,
    );

    await h.editAll(singles, ['s'], {'genre': 'Jazz'});
    await edit(firstAlbum, ['b', 'a']);
    await h.outbox.flush();
    expect(await _saidByNow(h), [_twoFiles]);

    await edit(otherAlbum, ['c']);
    await h.outbox.flush();
    expect(await _toasts(h, 2), [
      _twoFiles,
      'The file of Dusk was not changed. The edit is saved in the library '
          'only.',
    ]);
  });
}

void _filesLeftTests(_App app, _Server on) {
  test('an edit of an artist is told once with the files that stay as they '
      'are, without those that are written later', () async {
    final (h, server) = (app(), on());
    await _makeWav(h, server, ['c', 's']);
    final album = await h.editAll(
      firstAlbum,
      ['b', 'a'],
      {'genre': 'Folk'},
      mode: EditWriteMode.dbAndMaster,
    );
    server.filesLeft[album] = 2;
    await h.outbox.flush();
    expect(await _saidByNow(h), isEmpty);
    expect(server.asked, contains(album));

    final id = await _editBand(h, {'genre': 'Jazz'});
    server.filesLeft[id] = 1;
    await h.outbox.flush();
    expect(await _saidByNow(h), [_twoFiles]);

    server.filesLeft[id] = 0;
    expect(await _saidByNow(h), [_twoFiles]);
    expect(server.asked.where((asked) => asked == id).length, greaterThan(1));
  });
}

void _backgroundTests(_App app, _Server on) {
  test('an edit of an artist that the server saves in the background is told '
      'once with the files that stay as they are, and one of the library alone '
      'is not', () async {
    final (h, server) = (app(), on());
    await _makeWav(h, server, ['c', 's']);
    final library = server.acceptOnce();
    await _editBand(h, {'genre': 'Folk'}, mode: EditWriteMode.dbOnly);
    await h.outbox.flush();
    library.save();
    expect(await _saidByNow(h), isEmpty);

    final files = server.acceptOnce();
    final id = await _editBand(h, {'genre': 'Jazz'});
    await h.outbox.flush();
    expect(await _saidByNow(h), isEmpty);
    files.save(filesLeft: 1);
    expect(await _saidByNow(h), [_twoFiles]);

    server.filesLeft[id] = 0;
    expect(await _saidByNow(h), [_twoFiles]);
    expect(await h.entries(), isEmpty);
  });
}

/// Every number of files still to be written that the app holds from now on.
List<Object?> _numbersHeld(EditOutboxHarness h) {
  final numbers = <Object?>[];
  h.container.listen(
    followedBatchEditsProvider,
    (_, told) => numbers.addAll(told.filesLeft.values),
  );
  return numbers;
}

/// Edits the genre of 'b', whose file the server cannot change while this
/// device does not know that, and of 'a', [late] of whose files it writes
/// later.
Future<void> _editWithKeptFile(
  EditOutboxHarness h,
  EditServer server, {
  required int late,
}) async {
  server.tracks['b']!.codec = 'wav';
  final id = await h.editAll(
    firstAlbum,
    ['b', 'a'],
    {'genre': 'Jazz'},
    mode: EditWriteMode.dbAndMaster,
  );
  server.filesLeft[id] = late;
  await h.outbox.flush();
}

void _keptFileTests(_App app, _Server on) {
  test('a file that an edit saved at once did not change is told as that, and '
      'never as one that is still to be written', () async {
    final (h, server) = (app(), on());
    final numbers = _numbersHeld(h);
    await _editWithKeptFile(h, server, late: 0);

    expect(await _saidByNow(h), [
      'The file of Dawn was not changed. The edit is saved in the library '
          'only.',
    ]);
    expect(numbers, isEmpty);
    expect(server.asked, isEmpty);
  });

  test('beside a file that is written later, only the one that stays is told, '
      'and the number of files left is known at once', () async {
    final (h, server) = (app(), on());
    final numbers = _numbersHeld(h);
    await _editWithKeptFile(h, server, late: 1);

    expect(await _toasts(h, 1), [
      'The file of a track was not changed. The edit is saved in the library '
          'only.',
    ]);
    expect(numbers.toSet(), {1});
  });
}

void _lostAnswerTests(_App app, _Server on) {
  test('an edit whose answer is lost is told of a WAV file, which the server '
      'did not change, and not of a FLAC file', () async {
    final (h, server) = (app(), on());
    server.tracks['b']!.codec = 'wav';
    server.patches.loseAnswerOnce(saved: true);
    await _editFile(h, 'a', {'title': 'Written'});
    await h.outbox.flush();
    await h.outbox.flush();
    expect(await h.entries(), isEmpty);
    server.patches.loseAnswerOnce(saved: true);
    await _editFile(h, 'b', {'title': 'Daybreak'});
    await h.outbox.flush();
    await h.outbox.flush();

    expect(await h.entries(), isEmpty);
    expect(await _toasts(h, 1), [
      'The file of Daybreak was not changed. The edit is saved in the library '
          'only.',
    ]);
  });
}
