// Editing an album or an artist on its Get info page: what is sent, what is
// asked first and what the user is told.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/services/batch_edit_follower.dart';
import 'package:frontend/services/edit_outbox.dart';

import '../../helpers/edit_outbox_harness.dart';
import '../../helpers/edit_server.dart';
import '../../helpers/library_seed.dart';
import '../../helpers/short_timers.dart';
import 'get_info_harness.dart';

void main() {
  _albumTests();
  _fileWriteTests();
  _renameTests();
  _mergeTests();
  _refusalTests();
  _keptEditTests();
  _backgroundTests();
}

/// The tracks of the one batch that waits, with the revision each is edited at.
Future<Map<String, int?>> _queuedTracks(GetInfoCollectionHarness h) async => {
  for (final track in await h.db.select(h.db.pendingBatchTracks).get())
    track.uuidId: track.baseRevision,
};

void _albumTests() {
  test(
    'an album edit made offline has all of its tracks, also those that are '
    'not downloaded, and the page is view-only with the new values',
    () async {
      final h = await GetInfoCollectionHarness.create(
        firstAlbum,
        offline: true,
      );
      await h.finishDownload('a');
      await h.edit({'genre': 'Jazz', 'date': '1971-03-08'});
      await h.save();
      expect(h.state.isEditing, isFalse);
      expect(h.state.stored, {
        'album': 'Morning',
        'album_artist': 'The Band',
        'genre': 'Jazz',
        'year': 1971,
        'date': '1971-03-08',
      });
      expect(await h.told(1), ['Saved — will sync when online']);
      expect((await h.queued()).single.values, {
        'genre': 'Jazz',
        'date': '1971-03-08',
      });
      expect(await _queuedTracks(h), {'a': 1, 'b': 1});
    },
  );

  test('a mixed tag that holds nothing or only a space is not in the request, '
      'and each track keeps its own', () async {
    final h = await GetInfoCollectionHarness.create(firstAlbum);
    for (final (uuid, genre) in const [('a', 'Folk'), ('b', 'Ambient')]) {
      h.server.tracks[uuid]!.fields['genre'] = genre;
    }
    await h.giveGenres({'a': 'Folk', 'b': 'Ambient'});
    await h.edit({'genre': 'J'});
    h.type({'genre': ' '});
    expect(h.state.hasUnsavedChanges, isFalse);
    h.type({'album': 'Dawn'});
    h.commands.pressSave();
    await h.save();
    expect(await h.told(1), ['Saved']);
    final request = h.server.batches.single;
    expect(request['album'], 'Dawn');
    expect(request.keys, isNot(contains('genre')));
    expect(h.server.valuesOf('genre'), {
      'a': 'Folk',
      'b': 'Ambient',
      'c': null,
      's': null,
    });
  });

  test(
    'a track that a sync changed since Edit was pressed is sent with the '
    'version from before, and one that it added with its own',
    withoutShortWaits(() async {
      final h = await GetInfoCollectionHarness.create(firstAlbum);
      await h.edit({'genre': 'Jazz'});
      h.server
        ..change('a', {'title': 'Theirs'}) // revision 2
        ..add(placedTrack('n', (7, 'The Band'), (3, 'Morning'))); // revision 3
      await h.syncFromServer();
      await h.shows((state) => state.facts?.trackCount == 3);
      h.goOffline();
      await h.save();
      expect(await _queuedTracks(h), {'a': 1, 'b': 1, 'n': 3});
    }),
  );
  test(
    'a new name of an artist sends a track that a sync changed since Edit was '
    'pressed with the version from before, and one that it added with its own',
    withoutShortWaits(() async {
      final h = await GetInfoCollectionHarness.create(theBand);
      await h.edit({'artist': 'Trio'});
      h.server
        ..change('a', {'title': 'Theirs'}) // revision 2
        ..add(placedTrack('n', (7, 'The Band'), (3, 'Morning'))); // revision 3
      await h.syncFromServer();
      await h.shows((state) => state.facts?.trackCount == 5);
      h.goOffline();
      await h.save();
      expect(await _queuedTracks(h), {'a': 1, 'b': 1, 'c': 1, 's': 1, 'n': 3});
    }),
  );
}

void _fileWriteTests() {
  test('a file write names the number of files, without those that are WAV, '
      'and a no keeps the edit', () async {
    final h = await GetInfoCollectionHarness.create(theBand, offline: true);
    await h.writeMetadata(
      's',
      const TrackmetadataCompanion(codec: Value('pcm_s16le')),
    );
    await h.edit({'artist': 'Trio'});
    expect(h.state.writesFile, isFalse);
    h.commands.setWritesFile(writesFile: true);
    final question = (await h.save())!;
    expect(question.title, 'Update the master files on the server?');
    expect(question.body, contains(' 3 files '));
    expect(question.warning, 'This cannot be undone.');
    h.answer(yes: false);
    await h.shows((state) => !state.isSaving);
    expect(h.state.edit.values, {'artist': 'Trio'});
    expect(await h.queued(), isEmpty);

    await h.save();
    await h.agree();
    expect((await h.queued()).single.writeMode, 'db_and_master');
    h.commands.pressEdit();
    expect(h.state.writesFile, isFalse);
  });

  test('with the file switch alone, the tags the album has are written to its '
      'files', () async {
    final h = await GetInfoCollectionHarness.create(firstAlbum, offline: true);
    await h.edit();
    h.commands.setWritesFile(writesFile: true);
    expect((await h.save())?.body, contains(' 2 files '));
    await h.agree();
    final edit = (await h.queued()).single;
    expect(edit.writeMode, 'db_and_master');
    expect(edit.values, isEmpty);
  });

  test('an album of WAV files only is saved without that question', () async {
    final h = await GetInfoCollectionHarness.create(otherAlbum, offline: true);
    await h.writeMetadata(
      'c',
      const TrackmetadataCompanion(codec: Value('wav')),
    );
    await h.edit({'genre': 'Jazz'});
    h.commands.setWritesFile(writesFile: true);
    expect(await h.save(), isNull);
    expect((await h.queued()).single.writeMode, 'db_and_master');
  });
}

void _renameTests() {
  test('a name that differs only in case or spaces from the artist\'s own is '
      'saved without a question', () async {
    final h = await GetInfoCollectionHarness.create(theBand);
    await h.edit({'artist': ' THE band '});
    expect(await h.save(), isNull);
    expect(await h.told(1), ['Saved']);
    expect(h.state.title, 'THE band');
    expect(h.server.valuesOf('artist').values.toSet(), {'THE band'});
    expect(h.server.merges, isEmpty);
  });

  test('no name and the same name with spaces around it are not sent, and the '
      'page says why', () async {
    final h = await GetInfoCollectionHarness.create(theBand);
    await h.edit({'artist': ' '});
    await h.save();
    h.type({'artist': 'The Band '});
    await h.save();
    expect(h.messages, ['An artist needs a name.', 'No changes to save']);
    expect(h.state.isEditing, isTrue);
    expect(await h.queued(), isEmpty);
  });
}

/// Another artist, with an album that has the name of [firstAlbum].
final _quintet = [
  placedTrack('q', (5, 'Quintet'), (30, 'Morning')),
  placedTrack('r', (5, 'Quintet'), (31, 'Night')),
];

void _mergeTests() {
  test('a new name that another artist has asks first, with what moves and '
      'which albums get another name', () async {
    final h = await GetInfoCollectionHarness.create(
      theBand,
      otherTracks: _quintet,
    );
    await h.edit({'artist': 'quintet'});
    final question = (await h.save())!;
    expect(question.title, 'Merge two artists?');
    expect(
      question.body,
      'An artist named Quintet already exists. Saving merges the two and moves '
      '2 albums and 1 single to Quintet. The name changes on 4 tracks, and '
      'Quintet then has 6. The Band is no longer listed.\n\n'
      'Albums with the same name are not combined: Morning becomes Morning '
      '(The Band).',
    );
    expect(question.warning, 'This cannot be undone.');
    expect(question.confirmLabel, 'Merge and save');
    h.answer(yes: false);
    await h.shows((state) => !state.isSaving);
    expect(h.state.edit.values, {'artist': 'quintet'});
    expect(await h.queued(), isEmpty);
    expect(h.server.batches, isEmpty);
  });

  test(
    'after a yes, and one to the file write, the page shows the artist that '
    'has the tracks now',
    withoutShortWaits(() async {
      final h = await GetInfoCollectionHarness.create(
        theBand,
        otherTracks: _quintet,
      );
      await h.edit({'artist': 'Quintet'});
      h.commands.setWritesFile(writesFile: true);
      await h.save();
      final next = await h.agree();
      expect(next?.body, contains(' 4 files '));
      expect(h.server.batches, isEmpty);
      await h.agree();
      expect(await h.told(1), ['Saved']);
      expect(h.server.merges.single.into, 5);
      final state = await h.shows((state) => state.facts?.trackCount == 6);
      expect(state.title, 'Quintet');
      expect(state.stored, {'artist': 'Quintet'});
    }),
  );
}

void _refusalTests() {
  test(
    'a merge that the server refuses because a name is taken says so, and '
    'the artist is as before',
    withoutShortWaits(() async {
      for (final (code, sentence) in const [
        ('album_name_in_use', 'The album name "Morning (The Band)" is in use.'),
        ('name_in_use', 'Another track already has this file name.'),
      ]) {
        final h = await GetInfoCollectionHarness.create(
          theBand,
          otherTracks: _quintet,
        );
        h.server.answerOnce(refusal(409, code, sentence, retryable: false));
        await h.edit({'artist': 'Quintet'});
        await h.save();
        await h.agree();
        expect(await h.told(1), [sentence]);
        final state = await h.shows((state) => state.title == 'The Band');
        expect(state.stored, {'artist': 'The Band'});
        expect(state.facts?.trackCount, 4);
      }
    }),
  );

  test(
    'an album with more tracks than the server takes at once is refused '
    'without an offer to try again, and has its old tags',
    withoutShortWaits(() async {
      final h = await GetInfoCollectionHarness.create(firstAlbum);
      h.server.answerOnce((413, {'detail': 'Request body too large'}));
      await h.edit({'genre': 'Jazz'});
      await h.save();
      expect(await h.told(1), [
        'The server did not accept this edit. It was too large.',
      ]);
      expect(h.toasts.single.action, isNull);
      await h.shows((state) => state.stored['genre'] == null);
    }),
  );

  test(
    'a conflict names the tracks that changed, and nothing is saved',
    () async {
      final h = await GetInfoCollectionHarness.create(theBand);
      h.server
        ..change('c', {'title': 'Night'})
        ..change('a', {'title': 'Midday'});
      await h.edit({'artist': 'Trio'});
      await h.save();
      expect(await h.told(1), [
        'Not saved. These tracks were changed on the server: Dusk, Noon.',
      ]);
      expect(h.server.saved, isEmpty);
      expect(h.server.valuesOf('artist').values.toSet(), {'The Band'});
    },
  );
}

void _keptEditTests() {
  test(
    'an edit that could not be stored is kept, and Save works again',
    () async {
      final h = await GetInfoCollectionHarness.create(
        firstAlbum,
        offline: true,
      );
      await h.setStorageFull(isFull: true);
      await h.edit({'genre': 'Jazz'});
      await h.save();
      expect(h.messages, ["Couldn't save the changes."]);
      expect(h.failures.lines.single, startsWith("Couldn't save the changes."));
      expect(h.failures.lines.single, isNot(contains('disk full')));
      expect(h.state.edit.values, {'genre': 'Jazz'});
      await h.setStorageFull(isFull: false);
      await h.save();
      expect((await h.told(2)).last, 'Saved — will sync when online');
    },
  );

  test('a save without changes says so, and a yes to the question of Back '
      'drops the changes and closes the page', () async {
    final h = await GetInfoCollectionHarness.create(firstAlbum);
    h.container.read(navigationCommandsProvider)
      ..open(const OpenDownloads())
      ..open(const OpenGetInfo(firstAlbum));
    await h.edit();
    await h.save();
    expect(h.messages, ['No changes to save']);
    h.type({'genre': 'Jazz'});
    expect(h.commands.pressBack(), isTrue);
    h.answer(yes: true);
    expect(h.container.read(navigationProvider).pages, [const OpenDownloads()]);
    expect(await h.queued(), isEmpty);
  });
}

void _backgroundTests() {
  test(
    'an edit that the server saves in the background says so, and the page '
    'has its progress, not that of another album, until it is saved',
    () async {
      final h = await GetInfoCollectionHarness.create(firstAlbum);
      final outbox = h.container.read(editOutboxProvider);
      h.server.acceptOnce();
      final running = h.server.acceptOnce();
      final other = (await outbox.enqueueBatch(
        target: otherAlbum,
        tracks: const [BatchEditTrack(uuidId: 'c', baseRevision: 1)],
        edit: const MetadataEdit.empty().set('genre', 'Jazz'),
        writeMode: EditWriteMode.dbOnly,
      ))!;
      expect(await outbox.sendBatch(other), EditStanding.saving);
      await h.edit({'genre': 'Jazz'});
      await h.save();
      expect(await h.told(1), ['The server is saving the changes.']);
      await h.shows((state) => state.isServerSaving);
      expect(h.state.isSaving, isFalse);

      final id = h.server.batches.last['batch_id'] as String;
      h.container
          .read(followedBatchEditsProvider.notifier)
          .set(FollowedBatchEdits(progress: {other: 0.9, id: 0.5}));
      await h.shows((state) => state.serverProgress == 0.5);

      running.save();
      await outbox.sendBatches();
      await h.shows((state) => !state.isServerSaving);
      expect(h.state.serverProgress, isNull);
    },
  );

  test('the page of an artist says that the server saves their new name, not '
      'that it saves an edit of one of their albums', () async {
    final h = await GetInfoCollectionHarness.create(theBand);
    final outbox = h.container.read(editOutboxProvider);
    final albumEdit = h.server.acceptOnce();
    final album = (await outbox.enqueueBatch(
      target: otherAlbum,
      tracks: const [BatchEditTrack(uuidId: 'c', baseRevision: 1)],
      edit: const MetadataEdit.empty().set('genre', 'Jazz'),
      writeMode: EditWriteMode.dbOnly,
    ))!;
    expect(await outbox.sendBatch(album), EditStanding.saving);
    await h.open();
    expect(await h.container.read(sentBatchEditsProvider.future), hasLength(1));
    expect(h.state.isServerSaving, isFalse);

    albumEdit.save();
    await outbox.sendBatches();
    h.server.acceptOnce();
    h.commands.pressEdit();
    h.type({'artist': 'Trio'});
    await h.save();
    await h.shows((state) => state.isServerSaving);
  });
}
