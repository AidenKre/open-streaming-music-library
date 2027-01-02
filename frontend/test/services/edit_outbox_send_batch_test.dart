// Sending the edits of whole albums and artists: what is sent and when, and
// what each answer of the server does with them.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/stamped_server.dart';
import '../helpers/test_database.dart';

void main() {
  late AppDatabase db;
  late EditServer server;
  late EditOutboxHarness h;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = testDatabase();
    server = EditServer();
    h = await EditOutboxHarness.onServer(db, server);
  });

  EditOutboxHarness app() => h;
  _orderTests(app, () => server);
  _resendTests(app, () => server);
  _refusalTests(app, () => server);
  _keptTests(app, () => server);
}

typedef _App = EditOutboxHarness Function();
typedef _Server = EditServer Function();

const _tracks = {'b', 'a', 'c', 's'};

void _orderTests(_App app, _Server server) {
  group('queued batches', () {
    test('and track edits of the same tracks all save in the order they were '
        'made, with no conflict', () async {
      final h = app();
      await h.editTrack('a', {'title': 'T1', 'genre': 'G1'});
      final album = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'G2'});
      await h.editTrack('a', {'genre': 'G3'});
      final artist = await h.editAll(
        theBand,
        ['s', 'c', 'b', 'a'],
        {'year': 2001},
        mode: EditWriteMode.dbAndMaster,
      );
      await h.editTrack('b', {'year': 1999});

      await h.outbox.flush();

      expect(server().http.requests, [
        'PATCH /tracks/a',
        'POST /tracks/batch-edit',
        'PATCH /tracks/a',
        'POST /tracks/batch-edit',
        'PATCH /tracks/b',
        'GET /changes',
      ]);
      expect(server().conflicts, 0);
      expect(server().saved, [album, artist]);
      expect(server().batches.last['write_mode'], 'db_and_master');
      expect(server().valuesOf('genre'), {
        'b': 'G2',
        'a': 'G3',
        'c': null,
        's': null,
      });
      expect(server().valuesOf('year'), {
        'b': 1999,
        'a': 2001,
        'c': 2001,
        's': 2001,
      });
      expect(await h.entries(), isEmpty);
      expect(await h.shownOnAll('year'), server().valuesOf('year'));
    });

    test('an album edit and then an edit of one of its tracks both save, with '
        'no conflict', () async {
      final h = app();
      await h.editAll(firstAlbum, ['b', 'a'], {'album': 'Sunrise'});
      await h.editTrack('b', {'title': 'First light'});
      await h.outbox.flush();
      expect(server().conflicts, 0);
      expect(server().tracks['b']!.fields, containsPair('album', 'Sunrise'));
      expect(
        server().tracks['b']!.fields,
        containsPair('title', 'First light'),
      );
      expect(await h.entries(), isEmpty);
    });

    test('an edit made on a track whose revision this device did not know '
        'saves after the batch before it', () async {
      final h = app();
      await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      await h.editTrack('a', {'title': 'New'}, baseRevision: null);
      await h.outbox.flush();
      expect(server().conflicts, 0);
      expect(server().valuesOf('title')['a'], 'New');
    });

    test('a saved batch is the own edit of every track: a current download '
        'stays current and an outdated one outdated', () async {
      final h = app();
      for (final uuid in ['a', 'b']) {
        await markDownloaded(h.db, uuid);
      }
      server().change('b', {'genre': 'Theirs'});
      await h.sync();
      await h.editAll(
        firstAlbum,
        ['b', 'a'],
        {'year': 2001},
        revisions: {'b': 2},
      );
      await h.outbox.flush();
      expect(await h.track('a'), (revision: 3, staleDownload: false));
      expect(await h.track('b'), (revision: 4, staleDownload: true));
    });
  });
}

void _resendTests(_App app, _Server server) {
  group('a batch whose answer did not come', () {
    test('because the app was stopped is sent again as it was and applied '
        'once', () async {
      final h = app();
      final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      final held = server().holdOnce(savedFirst: true);
      final stopped = h.outbox.flush();
      await held.arrived;
      // Deleted after the save: the pull of the next start brings it.
      server().delete('b');

      final next = EditOutboxHarness.online(h.db, server());
      await next.sync();
      await next.outbox.flush();

      expect(server().batches, hasLength(2));
      expect(server().batches.last, server().batches.first);
      expect(server().batches.last['batch_id'], id);
      expect(server().saved, [id]);
      expect(server().tracks['a']!.revision, 2, reason: 'applied once');
      expect(await next.entries(), isEmpty);
      expect(await next.track('a'), (revision: 2, staleDownload: false));

      held.release();
      await stopped;
    });

    test('because the connection was lost stays queued, with the app online, '
        'and is sent again by the next flush', () async {
      final h = app();
      var offline = 0;
      server().http.client.addNetworkFailureListener(() => offline++);
      final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      final other = await h.editAll(otherAlbum, ['c'], {'genre': 'Rock'});
      server().loseAnswerOnce(saved: true);

      await h.outbox.flush();
      expect(server().batches, hasLength(1), reason: 'nobody is there');
      expect(offline, 0);
      expect((await h.batchEntry(id)).status, 'pending');
      expect(await h.shown('a', 'genre'), 'Jazz');

      await h.outbox.flush();
      expect(server().saved, [id, other]);
      expect(await h.entries(), isEmpty);
    });

    test('stays as it was sent when the next answer says only that the '
        'server is busy', () async {
      final h = app();
      await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      server().loseAnswerOnce(saved: true);
      await h.outbox.flush();
      server().answerOnce(serverBusy);
      await h.outbox.flush();
      await h.db.rejectUnsentEditsOfDeletedTracks(['b']);

      await h.outbox.flush();
      expect(server().batches, hasLength(3));
      expect(server().batches.last, server().batches.first);
      expect(await h.entries(), isEmpty);
    });
  });

  test('a batch that the server did not take goes on without a track that '
      'was deleted since', () async {
    final h = app();
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server().answerOnce(trackPendingDeletion);
    await h.outbox.flush();
    server().delete('b');
    await h.sync();
    await h.outbox.flush();
    expect(server().batches.last['tracks'], [
      {'uuid_id': 'a', 'base_revision': 1},
    ]);
    expect(server().valuesOf('genre')['a'], 'Jazz');
    expect(await h.entries(), isEmpty);
  });

  test('a batch answered by another server is as it was before', () async {
    final h = app();
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    await h.editAll(otherAlbum, ['c'], {'genre': 'Rock'});
    final before = await h.entries();
    server().http.stamp = otherInstance;

    await h.outbox.flush();

    expect(server().batches, hasLength(1));
    expect(await h.entries(), before);
    expect(
      h.container.read(serverBindingGateProvider).state,
      isA<BindingDifferentServer>(),
    );
  });
}

void _refusalTests(_App app, _Server server) {
  Future<(String, String?)> refuseWith(ServerAnswer answer) async {
    final h = app();
    server().tracks['a']!.fields['year'] = 1970; // as the album's row says
    await h.editTrack('a', {'title': 'Mine'});
    final id = await h.editAll(
      firstAlbum,
      ['b', 'a'],
      {'album': 'Sunrise', 'genre': 'Jazz'},
    );
    server().answerOnce(answer);
    await h.outbox.flush();
    final entry = await h.batchEntry(id);
    return (entry.status, entry.rejectionReason);
  }

  group('a batch answered with', () {
    for (final (name, answer) in [
      ('a track that is being deleted', trackPendingDeletion),
      ('a busy server', serverBusy),
    ]) {
      test('$name stays queued and is sent again', () async {
        expect(await refuseWith(answer), ('pending', null));
        expect(await app().shown('b', 'genre'), 'Jazz');
        await app().outbox.flush();
        expect(server().valuesOf('genre')['b'], 'Jazz');
      });
    }

    for (final (name, answer, sentence) in [
      (
        '404',
        (404, {'detail': 'Track not found'}),
        'The album or one of its tracks is no longer on the server.',
      ),
      (
        '413',
        (413, {'detail': 'Request body too large'}),
        'The server did not accept this edit. It was too large.',
      ),
      ('422', (422, {'detail': 'Year is locked.'}), 'Year is locked.'),
      (
        'a file name in use',
        refusal(409, 'name_in_use', 'The name is taken.', retryable: false),
        'The name is taken.',
      ),
      (
        'an id that has another request',
        operationConflict,
        'The server did not accept this edit. Make it again.',
      ),
    ]) {
      test('$name is rejected with a sentence, undone on every track and not '
          'sent again', () async {
        final h = app();
        expect(await refuseWith(answer), ('rejected', sentence));
        expect(await h.shownOnAll('genre'), {
          for (final uuid in _tracks) uuid: null,
        });
        expect(await h.shown('b', 'album'), 'Morning');
        expect(await h.shown('a', 'title'), 'Mine');
        expect((await h.albumRows())[3], ('Morning', 1970));
        await h.outbox.flush();
        expect(server().batches, hasLength(1));
      });
    }

    for (final (name, answer, sentence) in [
      ('a full disk', diskFull, 'Not enough space. Nothing was changed.'),
      (
        'a storage limit',
        refusal(507, 'storage_limit_exceeded', 'Limit.', retryable: true),
        'Limit.',
      ),
      (
        'a file the server may not read',
        refusal(500, 'track_file_unreadable', 'No access.', retryable: false),
        'No access.',
      ),
      (
        'another final refusal',
        refusal(403, 'edits_disabled', 'Edits are off.', retryable: false),
        'Edits are off.',
      ),
    ]) {
      test("$name is kept with the server's sentence and not sent again by "
          'itself', () async {
        final h = app();
        expect(await refuseWith(answer), ('pending', sentence));
        expect(await h.shown('b', 'genre'), 'Jazz');
        expect(await h.waitingSentences(), [sentence]);
        await h.outbox.flush();
        await h.sync();
        await h.outbox.flush();
        expect(server().batches, hasLength(1));
      });
    }
  });

  test('a rejected artist edit names the artist, and the edits behind it '
      'are sent', () async {
    final h = app();
    final id = await h.editAll(theBand, [..._tracks], {'genre': 'Jazz'});
    await h.editTrack('c', {'genre': 'Folk'});
    server().answerOnce((404, {'detail': 'Artist not found'}));
    await h.outbox.flush();
    expect(
      (await h.batchEntry(id)).rejectionReason,
      'The artist or one of their tracks is no longer on the server.',
    );
    expect(await h.shownOnAll('genre'), {
      'b': null,
      'a': null,
      'c': 'Folk',
      's': null,
    });
    expect(server().valuesOf('genre')['c'], 'Folk');
    expect(server().conflicts, 0);
  });
}

void _keptTests(_App app, _Server server) {
  group("a batch kept with the server's sentence", () {
    late String kept;
    setUp(() async {
      final h = app();
      kept = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      server().answerOnce(diskFull);
      await h.outbox.flush();
    });

    Future<void> expectSaved(EditOutboxHarness h) async {
      expect(server().saved, contains(kept));
      expect(await h.entries(), isEmpty);
    }

    test('holds back the later edits of its tracks only, and they save once '
        'it is retried', () async {
      final h = app();
      await h.editTrack('s', {'title': 'Another track'});
      await h.editTrack('a', {'title': 'Behind'});
      final behind = await h.editAll(theBand, [..._tracks], {'year': 2001});
      await h.editTrack('c', {'title': 'Behind both'});
      server().answerOnce(diskFull);
      await h.outbox.flush();
      expect(server().saved, isEmpty);
      expect(server().http.requestsMatching('PATCH'), ['PATCH /tracks/s']);

      await h.outbox.retry((await h.batchEntry(kept)).id);
      // The edits behind it go after it.
      await h.outbox.flush();
      expect(server().saved, [kept, behind]);
      expect(server().valuesOf('title'), {
        'b': 'Dawn',
        'a': 'Behind',
        'c': 'Behind both',
        's': 'Another track',
      });
      expect(server().conflicts, 0);
      await expectSaved(h);
    });

    test('is sent again when the app starts', () async {
      final next = EditOutboxHarness.online(app().db, server());
      await next.outbox.flush();
      await expectSaved(next);
    });

    test('is sent again once the person edits another track', () async {
      final h = app();
      await h.editTrack('s', {'title': 'New'});
      await h.outbox.flush();
      await expectSaved(h);
    });

    test('is sent again once the person edits another album, and that one is '
        'sent too', () async {
      final h = app();
      final other = await h.editAll(otherAlbum, ['c'], {'genre': 'Rock'});
      server().answerOnce(diskFull);
      await h.outbox.flush();
      expect(server().saved, [other]);
      expect(server().batches, hasLength(3));
    });

    test('is sent when retry is pressed while another batch is on its '
        'way', () async {
      final h = app();
      await h.editAll(otherAlbum, ['c'], {'genre': 'Rock'});
      server().answerOnce(diskFull);
      final held = server().holdOnce();
      final sending = h.outbox.flush();
      await held.arrived;
      final retried = h.outbox.retry((await h.batchEntry(kept)).id);
      held.release();
      await Future.wait([sending, retried]);
      await expectSaved(h);
    });
  });
}
