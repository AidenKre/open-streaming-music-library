// The edit of a whole album or artist whose tracks were moved or deleted
// before the server saved it: every track it was made for gets its values.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/edit_sync_mutex.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

void main() {
  late EditServer server;
  late EditOutboxHarness h;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    server = EditServer();
    h = await EditOutboxHarness.onServer(testDatabase(), server);
  });

  _ownMoveTests(() => h, () => server);
  _movedTogetherTests(() => h, () => server);
  _turnTests(() => h, () => server);
  _pullTests(() => h, () => server);
  _unreadChangesTests(() => h, () => server);
  _failedPullTest(() => h, () => server);
  _cutOffPullTest(() => h, () => server);
  _keepMineTests(() => h, () => server);
  _deletionTests(() => h, () => server);
  _goneTests(() => h, () => server);
}

typedef _App = EditOutboxHarness Function();
typedef _Server = EditServer Function();

const _albumGone = 'The album or one of its tracks is no longer on the server.';
const _artistGone =
    'The artist or one of their tracks is no longer on the server.';

/// The tracks a batch request listed, in its order.
List<Object?> _listed(Map<String, dynamic> batch) => [
  for (final track in batch['tracks'] as List) (track as Map)['uuid_id'],
];

void _ownMoveTests(_App app, _Server server) {
  group('an edit of an album', () {
    test('that one of its tracks left by an earlier queued edit reaches that '
        'track too', () async {
      final h = app();
      await h.editTrack('a', {'album': 'Other'});
      await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});

      await h.outbox.flush();

      expect(await h.entries(), isEmpty);
      expect(server().conflicts, 0);
      expect(
        [for (final sent in server().batches) _listed(sent)],
        [
          ['b'],
        ],
      );
      expect(server().valuesOf('genre'), {
        'b': 'Jazz',
        'a': 'Jazz',
        'c': null,
        's': null,
      });
      expect(server().valuesOf('album')['a'], 'Other');
      await h.sync();
      expect(await h.shownOnAll('genre'), server().valuesOf('genre'));
    });

    test('that was merged into another album by an earlier queued edit reaches '
        'its tracks there, and no other', () async {
      final h = app();
      await h.editAll(firstAlbum, ['b', 'a'], {'album': 'Evening'});
      await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});

      await h.outbox.flush();

      expect(await h.entries(), isEmpty);
      expect(server().valuesOf('album'), {
        'b': 'Evening',
        'a': 'Evening',
        'c': 'Evening',
        's': null,
      });
      expect(server().valuesOf('genre'), {
        'b': 'Jazz',
        'a': 'Jazz',
        'c': null,
        's': null,
      });
    });

    test('reaches a track whose move was saved before the edit was made and '
        'has not come back in a sync', () async {
      final h = app();
      await h.editTrack('a', {'album_artist': 'Solo'});
      await h.outbox.flush();
      await h.editTrack('a', {'title': 'New'}, baseRevision: 2);
      await h.outbox.flush();
      await h.editAll(
        firstAlbum,
        ['b', 'a'],
        {'genre': 'Jazz'},
        revisions: {'a': 3},
      );
      await h.outbox.flush();
      expect(await h.entries(), isEmpty);
      expect(server().valuesOf('genre')['a'], 'Jazz');
      expect(server().valuesOf('genre')['b'], 'Jazz');
    });

    test('reaches singles that another year has moved', () async {
      final h = app();
      await h.editTrack('s', {'year': 1999});
      await h.editAll(singles, ['s'], {'genre': 'Jazz'});
      await h.outbox.flush();
      expect(await h.entries(), isEmpty);
      expect(server().valuesOf('genre')['s'], 'Jazz');
    });

    test('keeps its place before the later edits of a track that '
        'left it', () async {
      final h = app();
      await h.editTrack('a', {'album': 'Other'});
      await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'G1', 'year': 1991});
      await h.editAll(theBand, ['b', 'a', 'c', 's'], {'genre': 'G2'});
      await h.editTrack('a', {'genre': 'G3', 'title': 'Last'});
      expect(await h.shown('a', 'genre'), 'G3');

      await h.outbox.flush();

      expect(await h.entries(), isEmpty);
      expect(server().conflicts, 0);
      expect(server().valuesOf('genre'), {
        'b': 'G2',
        'a': 'G3',
        'c': 'G2',
        's': 'G2',
      });
      expect(server().valuesOf('year')['a'], 1991);
      expect(server().valuesOf('title')['a'], 'Last');
    });

    test('and the later edit of a track that left it are both sent by the same '
        'flush', () async {
      final h = app();
      await h.editTrack('a', {'album': 'Other'});
      await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      await h.editTrack('a', {'genre': 'Folk'});
      await h.outbox.flush();
      expect(await h.entries(), isEmpty);
      expect(server().valuesOf('genre')['a'], 'Folk');
      expect(server().valuesOf('genre')['b'], 'Jazz');
    });
  });
}

void _movedTogetherTests(_App app, _Server server) {
  test('an edit of an artist whose tracks an earlier queued edit all gave '
      'another album artist is one request for that one', () async {
    final h = app();
    const tracks = ['b', 'a', 'c', 's'];
    final first = await h.editAll(theBand, tracks, {'album_artist': 'Solo'});
    final second = await h.editAll(theBand, tracks, {'genre': 'Jazz'});

    await h.outbox.flush();

    expect(server().http.requestsMatching('PATCH'), isEmpty);
    expect(server().saved, [first, second]);
    expect(server().batches, hasLength(2));
    expect(_listed(server().batches.last), tracks);
    expect(server().conflicts, 0);
    expect(server().valuesOf('genre').values, everyElement('Jazz'));
    expect(await h.entries(), isEmpty);
    expect(await h.shownOnAll('genre'), server().valuesOf('genre'));
  });

  test('an edit of an album that was moved is one request when it was moved to '
      'one of its own, and leaves out the tracks that were in the other album '
      'when it was merged', () async {
    final h = app();
    server().add(
      const SeedTrack(
        uuid: 'n',
        title: 'Night',
        artistId: 7,
        artist: 'The Band',
        albumId: 60,
        album: 'Noon',
      ),
    );
    await h.editAll(firstAlbum, ['b', 'a'], {'album': 'Noon'});
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    await h.editTrack('s', {'year': 1999});
    final alone = await h.editAll(singles, ['s'], {'genre': 'Rock'});

    await h.outbox.flush();

    expect(await h.entries(), isEmpty);
    expect(server().saved, contains(alone));
    expect(server().valuesOf('genre'), {
      'b': 'Jazz',
      'a': 'Jazz',
      'c': null,
      's': 'Rock',
      'n': null,
    });
  });
}

void _turnTests(_App app, _Server server) {
  for (final (name, send)
      in <(String, Future<void> Function(EditOutbox, EditOutboxHarness))>[
        ('a flush', (outbox, _) => outbox.flush()),
        ('a sync', (_, h) => h.sync()),
      ]) {
    test(
      'whoever waits to save an edit gets a turn while $name sends the edits '
      'of several tracks, and no other edit is tried once the server cannot be '
      'reached',
      () async {
        final h = app();
        for (final uuid in ['b', 'a', 'c']) {
          await h.editTrack(uuid, {'title': 'New'});
        }
        final order = <String>[];
        final others = <Future<void>>[];
        final patch = server().http.onPatchTrack;
        server().http.onPatchTrack = (uuid, body) {
          order.add(uuid);
          others.add(h.outbox.mutex.run(() async => order.add('after $uuid')));
          return patch(uuid, body);
        };

        await send(h.outbox, h);
        await Future.wait(others);

        expect(order, ['b', 'after b', 'a', 'after a', 'c', 'after c']);
        expect(server().valuesOf('title')['c'], 'New');
        expect(await h.entries(), isEmpty);

        await h.editTrack('b', {'title': 'Newer'});
        await h.editTrack('a', {'title': 'Newer'});
        order.clear();
        server().http.onPatchTrack = (uuid, _) {
          order.add(uuid);
          throw httpDown;
        };
        await send(h.outbox, h);
        expect(order.toSet(), {'b'});
        expect(await h.entries(), hasLength(2));
      },
    );
  }
}

void _pullTests(_App app, _Server server) {
  test('an edit of an album waits, and another one goes, while this device '
      'cannot read where the server moved a track; the next sync sends '
      'it', () async {
    final h = app();
    await h.sync();
    server().http.requests.clear();
    await h.editTrack('a', {'album': 'Other'});
    final waiting = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    final free = await h.editAll(otherAlbum, ['c'], {'genre': 'Rock'});
    server().http.changesStatus = 403;

    await h.outbox.flush();
    expect(server().saved, [free]);
    expect(server().http.requestsMatching('GET /changes'), hasLength(1));
    final entry = await h.batchEntry(waiting);
    expect((entry.status, entry.sent), ('pending', false));
    expect(await h.shown('a', 'genre'), 'Jazz');

    server().http.changesStatus = 200;
    await h.sync();
    await h.outbox.sendBatches();
    expect(server().saved, [free, waiting]);
    expect(server().valuesOf('genre')['a'], 'Jazz');
    expect(await h.entries(), isEmpty);
  });
}

void _unreadChangesTests(_App app, _Server server) {
  test('an edit of an album waits when the changes cannot be read after a '
      'refusal over a deleted track, and goes on without that track after the '
      'next sync', () async {
    final h = app();
    final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server().loseAnswerOnce(saved: false);
    await h.outbox.flush();
    server().delete('b');
    server().http.changesStatus = 403;
    await h.outbox.flush();
    final entry = await h.batchEntry(id);
    expect((entry.status, entry.sent), ('pending', false));
    expect(await h.shown('a', 'genre'), 'Jazz');

    server().http.changesStatus = 200;
    await h.sync();
    await h.outbox.sendBatches();
    expect(server().saved, [id]);
    expect(server().valuesOf('genre')['a'], 'Jazz');
    expect(await h.entries(), isEmpty);
  });

  test('an edit of an artist reaches its tracks after the person agreed to '
      'merge it into an artist this device did not know', () async {
    final h = app();
    server().add(
      const SeedTrack(
        uuid: 'n',
        title: 'Night',
        artistId: 50,
        artist: 'Octet',
        albumId: 60,
        album: 'Noon',
      ),
    );
    await h.rename(theBand, 'Octet');
    await h.editAll(theBand, ['b', 'a', 'c', 's'], {'genre': 'Jazz'});
    await h.outbox.flush();
    expect(server().batches, hasLength(1));
    await h.outbox.resolveKeepMine((await h.entries()).first.id);
    expect(await h.entries(), isEmpty);
    expect(server().valuesOf('genre'), {
      'b': 'Jazz',
      'a': 'Jazz',
      'c': 'Jazz',
      's': 'Jazz',
      'n': null,
    });
    expect((await h.artists()).values, ['Octet']);
  });
}

/// Counts how often the queue was told to send its batches.
class _CountedOutbox extends EditOutbox {
  _CountedOutbox(Ref ref)
    : super(
        db: ref.read(databaseProvider),
        api: ref.read(tracksApiProvider),
        mutex: ref.read(editSyncMutexProvider),
        ref: ref,
      );

  int sends = 0;

  @override
  Future<void> sendBatches() {
    sends++;
    return super.sendBatches();
  }
}

void _failedPullTest(_App app, _Server server) {
  test('a read of the changes that fails while the batches are sent does not '
      'start the sending again', () async {
    final db = app().db;
    final h = EditOutboxHarness(
      db,
      container: testContainer(
        db: db,
        api: server().http.client,
        offline: false,
        overrides: [
          autoVerifiedGateOverride(),
          editOutboxProvider.overrideWith(_CountedOutbox.new),
        ],
      ),
    );
    await h.editTrack('a', {'album': 'Other'});
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    await h.editTrack('c', {'album': 'Other'});
    await h.editAll(otherAlbum, ['c'], {'genre': 'Rock'});
    server().http.changesStatus = 403;
    await h.outbox.flush();
    expect(await h.entries(), hasLength(2));
    expect(server().http.requestsMatching('GET /changes'), hasLength(1));
    expect((h.outbox as _CountedOutbox).sends, 0);
  });
}

void _cutOffPullTest(_App app, _Server server) {
  test('an edit of an album waits when the sync after a refusal over a deleted '
      'track ends before it reads the changes, and the next sync saves it '
      'without that track', () async {
    final db = app().db;
    final gate = ControlledGate(db);
    addTearDown(gate.dispose);
    await verifyGate(gate, url: 'http://test', instanceId: testInstanceId);
    final h = EditOutboxHarness(
      db,
      container: testContainer(
        db: db,
        api: server().http.client,
        gate: gate.gate,
        offline: false,
      ),
    );
    final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    await h.editTrack('c', {'title': 'One'});
    await h.editTrack('s', {'title': 'Two'});
    server().delete('b');
    final patch = server().http.onPatchTrack;
    late Future<void> reconnected;
    server().http.onPatchTrack = (uuid, _) {
      if (server().batches.isNotEmpty) {
        reconnected = gate.gate.startConnection('http://test');
      }
      return trackPendingDeletion;
    };

    await h.outbox.flush();
    expect(server().http.requestsMatching('GET /changes'), isEmpty);
    final entry = await h.batchEntry(id);
    expect((entry.status, entry.sent), ('pending', false));
    expect(await h.shown('a', 'genre'), 'Jazz');

    server().http.onPatchTrack = patch;
    gate.respond(testInstanceId);
    await reconnected;
    await h.sync();
    await h.outbox.sendBatches();
    expect(server().saved, [id]);
    expect(_listed(server().batches.last), ['a']);
    expect(server().valuesOf('genre')['a'], 'Jazz');
    expect(await h.entries(), isEmpty);
  });
}

void _keepMineTests(_App app, _Server server) {
  test('Keep mine saves the edit of an album from which another device moved a '
      'track, and gives that track the same values and write mode', () async {
    final h = app();
    final bodies = <String, Map<String, dynamic>>{};
    final patch = server().http.onPatchTrack;
    server().http.onPatchTrack = (uuid, body) {
      bodies[uuid] = body;
      return patch(uuid, body);
    };
    final id = await h.editAll(
      firstAlbum,
      ['b', 'a'],
      {'genre': 'Jazz'},
      mode: EditWriteMode.dbAndMaster,
    );
    server().change('b', {'album': 'Elsewhere'});
    await h.outbox.flush();
    expect((await h.batchEntry(id)).status, 'conflicted');

    await h.outbox.resolveKeepMine((await h.batchEntry(id)).id);

    expect(await h.entries(), isEmpty);
    expect(server().saved, [id]);
    expect(_listed(server().batches.last), ['a']);
    expect(bodies, {
      'b': {'genre': 'Jazz', 'base_revision': 2, 'write_mode': 'db_and_master'},
    });
    expect(server().valuesOf('genre')['b'], 'Jazz');
    expect(server().valuesOf('genre')['a'], 'Jazz');
    expect(server().valuesOf('album')['b'], 'Elsewhere');
    expect(await h.shown('b', 'album'), 'Elsewhere');
  });

  test('a refusal of the values that a moved track got as its own edit puts '
      "back the server's", () async {
    final h = app();
    final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server().change('b', {'album': 'Elsewhere', 'genre': 'Theirs'});
    await h.outbox.flush();
    server().http.onPatchTrack = (_, _) => (422, {'detail': 'Locked.'});
    await h.outbox.resolveKeepMine((await h.batchEntry(id)).id);
    final entry = (await h.entries()).single;
    expect((entry.uuidId, entry.status), ('b', 'rejected'));
    expect(await h.shown('b', 'genre'), 'Theirs');
    expect(await h.shown('a', 'genre'), 'Jazz');
  });

  const solo = {'artist': 'Solo', 'album_artist': 'Solo'};

  test('Keep mine renames an artist without a track that another device gave '
      'another artist', () async {
    final h = app();
    server().change('a', {'artist': 'Guest'});
    await h.sync();
    final id = await h.rename(theBand, 'Octet');
    server().change('c', solo);
    server().change('s', {'album_artist': 'Solo'});
    await h.outbox.flush();
    await h.outbox.resolveKeepMine((await h.batchEntry(id)).id);

    expect(await h.entries(), isEmpty);
    expect(server().saved, [id]);
    expect(_listed(server().batches.last), unorderedEquals(['a', 'b', 's']));
    expect(server().http.requestsMatching('PATCH'), isEmpty);
    const artists = {'b': 'Octet', 'a': 'Guest', 'c': 'Solo', 's': 'Octet'};
    const albumArtists = {'b': 'Octet', 'a': 'Octet', 'c': 'Solo', 's': 'Solo'};
    expect(server().valuesOf('artist'), artists);
    expect(server().valuesOf('album_artist'), albumArtists);
    expect(await h.shownOnAll('artist'), artists);
    expect((await h.artists()).values, unorderedEquals(['Octet', 'Solo']));
  });

  test('the rename of an artist whose name no track has any more is refused, '
      'with a sentence', () async {
    final h = app();
    final id = await h.rename(theBand, 'Octet');
    for (final uuid in ['b', 'a', 'c', 's']) {
      server().change(uuid, solo);
    }
    await h.outbox.flush();
    await h.outbox.resolveKeepMine((await h.batchEntry(id)).id);
    final entry = await h.batchEntry(id);
    expect((entry.status, entry.rejectionReason), ('rejected', _artistGone));
    expect((await h.artists()).values, ['Solo']);
    expect(server().saved, isEmpty);
  });
}

void _deletionTests(_App app, _Server server) {
  test('a request whose answer was lost goes on without a track deleted since '
      'when it was not saved, and unchanged when it was', () async {
    final h = app();
    final unsaved = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server().loseAnswerOnce(saved: false);
    await h.outbox.flush();
    server().delete('b');
    await h.sync();
    await h.outbox.sendBatches();
    expect(
      [for (final sent in server().batches) _listed(sent)],
      [
        ['b', 'a'],
        ['b', 'a'],
        ['a'],
      ],
    );
    expect(server().saved, [unsaved]);
    expect(await h.entries(), isEmpty);

    final saved = await h.editAll(otherAlbum, ['c'], {'genre': 'Rock'});
    server().loseAnswerOnce(saved: true);
    await h.outbox.flush();
    server().change('c', {'album': 'Elsewhere'});
    final revision = server().tracks['c']!.revision;
    await h.sync();
    await h.outbox.sendBatches();
    final [first, second] = server().batches.sublist(3);
    expect(second, first);
    expect(server().saved, [unsaved, saved]);
    expect(server().tracks['c']!.revision, revision, reason: 'applied once');
    expect(await h.entries(), isEmpty);
  });

  test('an edit of an album goes on without a track whose deletion this '
      'device had not heard of', () async {
    final h = app();
    final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server().delete('b');
    await h.outbox.flush();
    expect(server().saved, [id]);
    expect(server().valuesOf('genre')['a'], 'Jazz');
    expect(await h.entries(), isEmpty);
    expect((await h.shownOnAll('genre')).keys, isNot(contains('b')));
  });

  test('a track that is being deleted shows that a request with a lost answer '
      'was not saved: the track leaves the edit once it is gone', () async {
    final h = app();
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server().loseAnswerOnce(saved: false);
    await h.outbox.flush();
    server().answerOnce(trackPendingDeletion);
    await h.outbox.flush();
    server().delete('b');
    await h.sync();
    await h.outbox.sendBatches();
    expect(
      [for (final sent in server().batches) _listed(sent)],
      [
        ['b', 'a'],
        ['b', 'a'],
        ['a'],
      ],
    );
    expect(await h.entries(), isEmpty);
  });

  test('an edit that the server refused in the background over a deleted track '
      'is sent again without it', () async {
    final h = app();
    final id = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    final background = server().acceptOnce();
    await h.outbox.flush();
    server().delete('b');
    background.refuse((404, {'detail': 'Track not found'}));
    final emptied = h.db
        .select(h.db.pendingEdits)
        .watch()
        .firstWhere((entries) => entries.isEmpty);
    await h.outbox.sendBatches();
    await emptied;
    expect(server().saved, [id]);
    expect(_listed(server().batches.last), ['a']);
    expect(await h.entries(), isEmpty);
  });
}

void _goneTests(_App app, _Server server) {
  for (final (name, target, tracks, sentence) in [
    ('album', otherAlbum, ['c'], _albumGone),
    ('artist', theBand, ['b', 'a', 'c', 's'], _artistGone),
  ]) {
    test('an edit whose last track was deleted has the sentence for an $name, '
        'also when an answer to it was lost', () async {
      final h = app();
      final lost = await h.editAll(target, tracks, {'genre': 'Jazz'});
      server().loseAnswerOnce(saved: false);
      await h.outbox.flush();
      final unsent = await h.editAll(target, tracks, {'year': 2001});
      tracks.forEach(server().delete);
      await h.sync();
      await h.outbox.sendBatches();
      final Iterable<PendingEdit> entries = await h.entries();
      expect(
        [for (final e in entries) (e.batchId, e.status, e.rejectionReason)],
        [(lost, 'rejected', sentence), (unsent, 'rejected', sentence)],
      );
      expect(server().batches, hasLength(2));
    });
  }
}
