// The edit of a whole album or artist that met a newer version of one of its
// tracks: what the conflict keeps, and what each of the two answers does.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/test_database.dart';

/// Another track of [firstAlbum].
const _added = SeedTrack(
  uuid: 'n',
  title: 'Night',
  artistId: 7,
  artist: 'The Band',
  albumId: 3,
  album: 'Morning',
);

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

  /// An edit of [firstAlbum] that is in conflict: another device changed 'b',
  /// and 'n' came into the album.
  Future<PendingEdit> conflicted() async {
    final id = await h.editAll(
      firstAlbum,
      ['b', 'a'],
      {'album': 'Sunrise', 'genre': 'Jazz'},
    );
    server
      ..change('b', {'genre': 'Theirs', 'title': 'Daybreak'})
      ..add(_added);
    await h.outbox.flush();
    return h.batchEntry(id);
  }

  _conflictTest(() => h, () => server, conflicted);
  _keepMineTests(() => h, () => server, conflicted);
  _olderPageTests(() => h, () => server, conflicted);
  _takeServerTests(() => h, () => server, conflicted);
}

typedef _App = EditOutboxHarness Function();
typedef _Server = EditServer Function();
typedef _Conflicted = Future<PendingEdit> Function();

void _conflictTest(_App app, _Server server, _Conflicted conflicted) {
  test("a batch conflict saves nothing and is one open conflict with the "
      "server's revision of every track it named, also of one this device "
      'does not know; it holds back the edits of its tracks only', () async {
    final h = app();
    final entry = await conflicted();
    expect(server().saved, isEmpty);
    expect(server().valuesOf('genre'), {
      'b': 'Theirs',
      'a': null,
      'c': null,
      's': null,
      'n': null,
    });

    final open = await h.outbox.watchConflicts().first;
    expect(open, [entry]);
    expect(await h.revisionsOf(entry.batchId!), {
      'b': (1, 2),
      'a': (1, null),
      'n': (null, 3),
    });
    expect(await h.shown('a', 'genre'), 'Jazz');

    await h.editTrack('a', {'title': 'Behind'});
    await h.editTrack('c', {'title': 'Free'});
    await h.outbox.flush();
    expect(server().http.requestsMatching('PATCH'), ['PATCH /tracks/c']);
    expect(server().batches, hasLength(1));
  });
}

void _olderPageTests(_App app, _Server server, _Conflicted conflicted) {
  group('an edit of a track behind a batch in conflict, from before it', () {
    test(
      'asks after Keep mine when another device changed the track',
      () async {
        final h = app();
        final entry = await conflicted();
        await h.editTrack('b', {'title': 'Behind'});
        await h.outbox.resolveKeepMine(entry.id);

        expect(server().valuesOf('title')['b'], 'Daybreak');
        expect(server().conflicts, 2);
        expect(
          [for (final e in await h.entries()) '${e.status} ${e.values}'],
          ['conflicted {title: Behind}'],
        );
      },
    );
  });
}

void _keepMineTests(_App app, _Server server, _Conflicted conflicted) {
  group('Keep mine on a batch', () {
    test("sends it again on the server's revisions with the tracks this "
        'device did not know, and then the edit behind it', () async {
      final h = app();
      final entry = await conflicted();
      await h.sync();
      await h.editTrack('b', {'title': 'Behind'}, baseRevision: 2);
      await h.outbox.resolveKeepMine(entry.id);

      expect(server().batches.last['tracks'], [
        {'uuid_id': 'b', 'base_revision': 2},
        {'uuid_id': 'a', 'base_revision': 1},
        {'uuid_id': 'n', 'base_revision': 3},
      ]);
      expect(server().conflicts, 1, reason: 'only the first one');
      expect(server().valuesOf('genre'), {
        'b': 'Jazz',
        'a': 'Jazz',
        'c': null,
        's': null,
        'n': 'Jazz',
      });
      expect(server().valuesOf('title')['b'], 'Behind');
      expect(await h.entries(), isEmpty);
    });

    test("shows the edit on what a sync brought since, and a refusal puts "
        "the server's values back there", () async {
      final h = app();
      final entry = await conflicted();
      await h.sync();
      expect(await h.shown('n', 'genre'), 'Jazz');
      server().answerOnce((422, {'detail': 'Locked.'}));
      await h.outbox.resolveKeepMine(entry.id);
      expect((await h.batchEntry(entry.batchId!)).status, 'rejected');
      expect(await h.shownOnAll('genre'), {
        'b': 'Theirs',
        'a': null,
        'c': null,
        's': null,
      });
      expect(await h.shown('n', 'genre'), isNull);
      expect(await h.shown('b', 'title'), 'Daybreak');
    });

    test('sends it without a track that was deleted since the '
        'conflict', () async {
      final h = app();
      final entry = await conflicted();
      server().delete('a');
      await h.sync();
      await h.outbox.resolveKeepMine(entry.id);
      expect(server().saved, [entry.batchId]);
      expect(server().valuesOf('genre')['b'], 'Jazz');
      expect(await h.entries(), isEmpty);
    });

    test('that meets a newer version again is in conflict again', () async {
      final h = app();
      final entry = await conflicted();
      server().change('a', {'genre': 'Theirs too'});
      await h.outbox.resolveKeepMine(entry.id);
      expect((await h.batchEntry(entry.batchId!)).status, 'conflicted');
      expect(await h.revisionsOf(entry.batchId!), {
        'b': (2, null),
        'a': (1, 4),
        'n': (3, null),
      });
      await h.outbox.resolveKeepMine(entry.id);
      expect(server().saved, [entry.batchId]);
    });
  });

  test('Keep mine shows the edit at once on a track that came into the album '
      'on this device after the edit was made', () async {
    final h = app();
    final id = await h.editAll(
      firstAlbum,
      ['b', 'a'],
      {'genre': 'Jazz', 'year': 2001},
    );
    server().add(_added);
    server().answerOnce(serverBusy);
    await h.outbox.flush();
    await h.sync();
    await h.outbox.flush();
    expect((await h.batchEntry(id)).status, 'conflicted');
    await h.editTrack('n', {'title': 'Mine', 'genre': 'Folk'}, baseRevision: 2);
    expect(await h.shown('n', 'genre'), 'Folk');

    final held = server().holdOnce();
    final kept = h.outbox.resolveKeepMine((await h.batchEntry(id)).id);
    await held.arrived;
    expect(await h.shown('n', 'genre'), 'Folk', reason: 'the later edit');
    expect(await h.shown('n', 'year'), 2001);
    held.release((422, {'detail': 'Locked.'}));
    await kept;
    expect(await h.shown('n', 'genre'), 'Folk');
    expect(await h.shown('n', 'year'), isNull);
    expect(server().valuesOf('genre')['n'], 'Folk');
    expect(server().conflicts, 1);
  });
}

void _takeServerTests(_App app, _Server server, _Conflicted conflicted) {
  group('Take server on a batch', () {
    test('with a conflict on one of its two tracks reads that one only, and '
        "both show the server's values", () async {
      final h = app();
      final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      server().change('b', {'genre': 'Theirs'});
      await h.outbox.flush();
      server().http.requests.clear();
      await h.editTrack('a', {'title': 'Mine'});
      await h.outbox.resolveTakeServer((await h.batchEntry(id)).id);

      expect(server().http.requestsMatching('GET /tracks/'), ['GET /tracks/b']);
      expect(await h.shown('b', 'genre'), 'Theirs');
      expect(await h.shown('a', 'genre'), isNull);
      expect(server().valuesOf('title')['a'], 'Mine');
      expect(server().conflicts, 1);
      expect(await h.entries(), isEmpty);
    });

    test('is done at once when the track in conflict was deleted, and the edit '
        'behind it is sent', () async {
      final h = app();
      final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      server().change('b', {'genre': 'Theirs'});
      await h.outbox.flush();
      server().http.requests.clear();
      await h.editTrack('a', {'title': 'Mine'});
      server().delete('b');
      await h.sync();
      await h.outbox.resolveTakeServer((await h.batchEntry(id)).id);

      expect(server().http.requestsMatching('GET /tracks/'), isEmpty);
      expect(await h.shown('a', 'genre'), isNull);
      expect(server().valuesOf('title')['a'], 'Mine');
      expect(await h.entries(), isEmpty);
    });

    test('shows what the server has on every track, and the '
        'edit behind it stays and saves without a conflict', () async {
      final h = app();
      final entry = await conflicted();
      await h.editTrack('b', {'year': 1999});
      await h.outbox.resolveTakeServer(entry.id);

      expect(server().http.requestsMatching('GET /tracks/').toSet(), {
        'GET /tracks/b',
        'GET /tracks/n',
      });
      expect(server().batches, hasLength(1));
      expect(await h.shownOnAll('genre'), {
        'b': 'Theirs',
        'a': null,
        'c': null,
        's': null,
      });
      expect(await h.shown('n', 'title'), 'Night');
      expect((await h.albumRows())[3]!.$1, 'Morning');
      expect(await h.foundTracks('Sunrise'), isEmpty);
      expect(await h.foundTracks('Daybreak'), {'b'});

      expect(await h.shown('b', 'year'), 1999);
      expect(server().valuesOf('year')['b'], 1999);
      expect(server().conflicts, 1);
      expect(await h.entries(), isEmpty);
    });

    test('asks again after the next sync only for the tracks it could not '
        'read', () async {
      final h = app();
      final entry = await conflicted();
      final read = server().http.onGetTrack;
      server().http.onGetTrack = (uuid) =>
          uuid == 'n' ? (500, {'detail': 'broken'}) : read(uuid);
      await h.outbox.resolveTakeServer(entry.id);
      expect((await h.batchEntry(entry.batchId!)).status, 'take_server');
      expect(await h.shown('b', 'genre'), 'Theirs');

      server().http.onGetTrack = read;
      server().http.requests.clear();
      await h.sync();
      expect(server().http.requestsMatching('GET /tracks/'), ['GET /tracks/n']);
      expect(await h.entries(), isEmpty);
      expect(await h.shown('n', 'genre'), isNull);
    });
  });
}
