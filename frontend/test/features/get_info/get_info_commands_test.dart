// Editing a track on its Get info page: what is saved, what is asked first and
// what the user is told.
import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/get_info/viewmodel/get_info_reading.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/services/edit_outbox.dart';

import '../../helpers/run_async_until.dart';
import 'get_info_harness.dart';

void main() {
  _savedTests();
  _changeTests();
  _fileWriteTests();
  _failureTests();
  _goneTests();
  _backTests();
}

void _savedTests() {
  test('an edit made offline is queued and told to sync later, and the page is '
      'view-only with the new values', () async {
    final h = await GetInfoHarness.create(offline: true);
    await h.edit({'title': 'Midday', 'date': '1971-03-08'});
    await h.save();
    expect(h.state.isEditing, isFalse);
    expect(h.state.edit.isEmpty, isTrue);
    expect(h.state.stored['title'], 'Midday');
    expect(h.state.stored['year'], 1971);
    expect(await h.told(1), ['Saved — will sync when online']);
    expect((await h.queued()).single.values, {
      'title': 'Midday',
      'date': '1971-03-08',
    });
    expect(h.server.patched, isEmpty);
  });

  test('the new values stand on the page before the library tells of them, and '
      'make way for what a later sync brings', () async {
    final h = await GetInfoHarness.create(offline: true);
    await h.edit({'title': 'Midday'});
    final gate = Completer<void>();
    h.reads.trackGate = gate.future;
    await h.save();
    expect(h.state.isEditing, isFalse);
    expect(h.state.title, 'Midday');
    expect(h.state.stored['title'], 'Midday');
    gate.complete();
    await h.writeMetadata(
      'a',
      const TrackmetadataCompanion(title: Value('Theirs')),
    );
    await h.shows((state) => state.stored['title'] == 'Theirs');
  });

  test('online, "Saved" is said once the server has the edit', () async {
    final h = await GetInfoHarness.create();
    final held = h.server.patches.holdOnce();
    await h.edit({'title': 'Midday'});
    await h.save();
    await held.arrived;
    expect(h.state.isEditing, isFalse);
    expect(h.messages, isEmpty);
    held.release();
    expect(await h.told(1), ['Saved']);
    expect(h.server.valuesOf('title')['a'], 'Midday');
  });

  test('an edit the server refuses is not told as saved', () async {
    final h = await GetInfoHarness.create();
    h.server.patches.answerOnce((422, {'detail': 'No.'}));
    await h.edit({'title': 'Refused'});
    await h.save();
    await h.shows((state) => state.stored['title'] == 'Noon');
    h.goOffline();
    await h.edit({'title': 'Midday'});
    await h.save();
    expect(await h.told(1), ['Saved — will sync when online']);
  });

  test('an edit that waits behind one in conflict is not told to wait for a '
      'connection', () async {
    final h = await GetInfoHarness.create();
    h.server.change('a', {'title': 'Theirs'});
    await h.edit({'title': 'Midday'});
    await h.save();
    await h.container.read(editOutboxProvider).flush();
    expect((await h.queued()).single.status, PendingEditStatus.conflicted);
    await h.edit({'genre': 'Jazz'});
    await h.save();
    expect(await h.told(1), ['Saved on this device. Not on the server yet.']);
  });

  test('Save pressed twice saves once', () async {
    final h = await GetInfoHarness.create();
    await h.edit({'title': 'Midday'});
    h.commands.pressSave();
    expect(h.state.isSaving, isTrue);
    await h.save();
    expect(await h.told(1), ['Saved']);
    expect(h.server.patched, [('a', 1)]);
  });
}

void _changeTests() {
  test('a save without changes says so and sends nothing, also when a value '
      'was typed back', () async {
    final h = await GetInfoHarness.create();
    await h.edit();
    await h.save();
    expect(h.messages, ['No changes to save']);
    h.type({'title': 'Midday', 'genre': 'Jazz'});
    expect(h.state.hasUnsavedChanges, isTrue);
    h.type({'title': 'Noon', 'genre': null});
    expect(h.state.hasUnsavedChanges, isFalse);
    await h.save();
    expect(h.messages, ['No changes to save', 'No changes to save']);
    expect(h.state.isEditing, isTrue);
    expect(await h.queued(), isEmpty);
    expect(h.server.patched, isEmpty);
  });

  test(
    'a cleared tag is sent as cleared, and an untouched one is not sent',
    () async {
      final h = await GetInfoHarness.create(offline: true);
      await h.edit({'album_artist': null});
      await h.save();
      expect((await h.queued()).single.values, {'album_artist': null});
    },
  );

  test('a year typed while the release date is emptied is kept on the page, on '
      'this device and on the server', () async {
    final h = await GetInfoHarness.create();
    await h.writeMetadata(
      'a',
      const TrackmetadataCompanion(
        year: Value(1999),
        date: Value('1999-05-01'),
      ),
    );
    await h.edit();
    await h.shows((state) => state.stored['year'] == 1999);
    h.type({'year': 2001, 'date': null});
    final read = Completer<void>();
    h.reads.trackGate = read.future;
    final held = h.server.patches.holdOnce();
    await h.save();
    await held.arrived;
    expect(h.state.stored['year'], 2001);
    final row = await (h.db.select(
      h.db.trackmetadata,
    )..where((track) => track.uuidId.equals('a'))).getSingle();
    expect((row.year, row.date), (2001, '2001'));
    read.complete();
    held.release();
    expect(await h.told(1), ['Saved']);
    expect(h.server.valuesOf('year')['a'], 2001);
    expect(h.server.valuesOf('date')['a'], '2001');
  });

  test('a value typed over a newer one is a change, also when it is the one '
      'from before', () async {
    final h = await GetInfoHarness.create();
    await h.edit();
    await h.syncTitle('Theirs', revision: 5);
    await h.shows((state) => state.stored['title'] == 'Theirs');
    h.type({'title': 'Noon'});
    expect(h.state.hasUnsavedChanges, isTrue);
    h.goOffline();
    await h.save();
    final queued = (await h.queued()).single;
    expect(queued.values, {'title': 'Noon'});
    expect(queued.baseRevision, 1);
  });

  test('Cancel drops the changes without a question', () async {
    final h = await GetInfoHarness.create();
    await h.edit({'title': 'Midday'});
    h.commands
      ..setWritesFile(writesFile: true)
      ..pressCancel();
    expect(h.prompt, isNull);
    expect(h.state.isEditing, isFalse);
    h.commands.pressEdit();
    expect(h.state.edit.isEmpty, isTrue);
    expect(h.state.writesFile, isFalse);
  });

  test(
    'an edit builds on the version the user saw when Edit was pressed',
    () async {
      final h = await GetInfoHarness.create();
      await h.edit({'title': 'Midday'});
      await h.syncTitle('Theirs', revision: 5);
      await h.shows((state) => state.stored['title'] == 'Theirs');
      expect(h.state.edit.values, {'title': 'Midday'});
      h.goOffline();
      await h.save();
      expect((await h.queued()).single.baseRevision, 1);
    },
  );
}

void _fileWriteTests() {
  test('the switch stays on while editing when the file write that waited is '
      'done', () async {
    final h = await GetInfoHarness.create(offline: true);
    await h.edit({'title': 'Midday'});
    h.commands.setWritesFile(writesFile: true);
    await h.save();
    h.answer(yes: true);
    await h.shows((state) => !state.isEditing && state.writesFile);
    h.commands.pressEdit();
    h.goOnline();
    await h.container.read(editOutboxProvider).flush();
    await turnsUntil(
      () =>
          !h.container.read(getInfoReadingProvider(h.opened)).isFileWriteQueued,
      reason: 'the file write to be done',
    );
    h.type({'title': 'Night'});
    expect(h.state.writesFile, isTrue);
    expect(await h.save(), isNotNull);
  });

  test('a file write asks first; a no saves nothing and keeps the edit, and a '
      'yes saves it', () async {
    final h = await GetInfoHarness.create(offline: true);
    await h.edit({'title': 'Midday'});
    h.commands.setWritesFile(writesFile: true);
    final question = (await h.save())!;
    expect(question.body, contains('1 file'));
    expect(question.body, contains('move'));
    expect(question.warning, 'This cannot be undone.');
    h.answer(yes: false);
    await h.shows((state) => !state.isSaving);
    expect(h.state.isEditing, isTrue);
    expect(h.state.edit.values, {'title': 'Midday'});
    expect(h.state.writesFile, isTrue);
    expect(await h.queued(), isEmpty);
    expect(h.messages, isEmpty);

    await h.save();
    h.answer(yes: true);
    await h.shows((state) => !state.isEditing);
    expect((await h.queued()).single.writeMode, 'db_and_master');
  });

  test('while a file write waits the switch is on, and the next save asks '
      'again even with it turned off', () async {
    final h = await GetInfoHarness.create(offline: true);
    await h.edit({'title': 'Midday'});
    h.commands.setWritesFile(writesFile: true);
    await h.save();
    h.answer(yes: true);
    await h.shows((state) => !state.isEditing && state.writesFile);

    h.commands
      ..pressEdit()
      ..changeTag('title', 'Night');
    expect(h.state.writesFile, isTrue);
    h.commands.setWritesFile(writesFile: false);
    expect(h.state.writesFile, isFalse);
    expect(await h.save(), isNotNull);
    h.answer(yes: false);
    await h.shows((state) => !state.isSaving);
    expect((await h.queued()).single.values, {'title': 'Midday'});
  });
}

void _failureTests() {
  test('an edit that could not be stored keeps every typed value, and Save '
      'works again', () async {
    final h = await GetInfoHarness.create(offline: true);
    await h.setStorageFull(isFull: true);
    await h.edit({'title': 'Midday', 'genre': 'Jazz', 'year': null});
    await h.save();
    expect(h.messages, ["Couldn't save the changes."]);
    expect(h.failures.lines.single, startsWith("Couldn't save the changes."));
    expect(h.failures.lines.single, isNot(contains('disk full')));
    expect(h.state.isEditing, isTrue);
    expect(h.state.edit.values, {
      'title': 'Midday',
      'genre': 'Jazz',
      'year': null,
    });

    await h.setStorageFull(isFull: false);
    await h.save();
    expect((await h.queued()).single.values, {
      'title': 'Midday',
      'genre': 'Jazz',
    });
    expect((await h.told(2)).last, 'Saved — will sync when online');
  });
}

void _goneTests() {
  test('a track that a sync removes takes the unsaved changes with it, and '
      'nothing is sent', () async {
    final h = await GetInfoHarness.create();
    await h.edit({'title': 'Midday'});
    await h.removeFromLibrary(['a']);
    await h.shows((state) => state.status is EmptyStatus);
    expect(h.state.isEditing, isFalse);
    h.commands.pressSave();
    expect(h.state.isSaving, isFalse);
    expect(h.commands.pressBack(), isFalse);
    expect(h.prompt, isNull);
    expect(await h.queued(), isEmpty);
    expect(h.server.patched, isEmpty);
  });

  test(
    'a yes to the question after the track was removed sends nothing',
    () async {
      final h = await GetInfoHarness.create();
      await h.edit({'title': 'Midday'});
      h.commands.setWritesFile(writesFile: true);
      await h.save();
      await h.removeFromLibrary(['a']);
      h.answer(yes: true);
      await h.shows((state) => !state.isSaving);
      expect(await h.queued(), isEmpty);
      expect(h.messages, isEmpty);
    },
  );
}

void _backTests() {
  test('Back asks before unsaved changes are lost: a no keeps them, a yes '
      'closes the page', () async {
    final h = await GetInfoHarness.create();
    final page = OpenGetInfo(h.opened);
    h.container.read(navigationCommandsProvider)
      ..open(const OpenDownloads())
      ..open(page);
    List<Destination> pages() => h.container.read(navigationProvider).pages;
    await h.edit();
    expect(h.commands.pressBack(), isFalse);

    h.type({'title': 'Midday'});
    expect(h.commands.pressBack(), isTrue);
    h.answer(yes: false);
    expect(h.state.edit.values, {'title': 'Midday'});
    expect(pages(), [const OpenDownloads(), page]);

    h.commands.pressBack();
    h.answer(yes: true);
    expect(pages(), [const OpenDownloads()]);
    expect(await h.queued(), isEmpty);
  });

  test('Back while a save runs asks nothing and keeps the page until the edit '
      'is stored', () async {
    final h = await GetInfoHarness.create(offline: true);
    await h.setStorageFull(isFull: true);
    await h.edit({'title': 'Midday'});
    h.commands.pressSave();
    expect(h.commands.pressBack(), isTrue);
    expect(h.prompt, isNull);
    await h.shows((state) => !state.isSaving);
    expect(h.state.edit.values, {'title': 'Midday'});
  });
}
