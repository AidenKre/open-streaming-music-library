// The edit of a whole album or artist into which the person's own edits moved
// tracks that this device does not list there yet.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';

void main() {
  late EditServer server;
  late EditOutboxHarness h;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    server = EditServer();
    h = await EditOutboxHarness.onServer(testDatabase(), server);
    await h.sync();
  });

  _albumTests(() => h, () => server);
  _laterMoveTests(() => h, () => server);
  _laterBatchTests(() => h, () => server);
  _artistTests(() => h, () => server);
  _lookupTests();
  _propertyTests(() => h, () => server);
}

typedef _App = EditOutboxHarness Function();
typedef _Server = EditServer Function();

/// Everything was saved, without a conflict, and [genres] are the genres.
Future<void> _expectSaved(
  EditOutboxHarness h,
  EditServer server,
  Map<String, Object?> genres,
) async {
  expect(server.conflicts, 0);
  expect(await h.entries(), isEmpty);
  expect(server.valuesOf('genre'), genres);
  expect(await h.shownOnAll('genre'), genres);
}

void _albumTests(_App app, _Server server) {
  group('an edit of an album', () {
    for (final isSavedBefore in [false, true]) {
      test('reaches a track that an own edit moved into it, '
          '${isSavedBefore ? 'saved before' : 'still queued'}', () async {
        final h = app();
        await h.editTrack('a', {'album': ' evening'});
        if (isSavedBefore) {
          server().http.changesStatus = 403;
          await h.outbox.flush();
          server().http.changesStatus = 200;
        }
        final id = await h.editAll(otherAlbum, ['c'], {'genre': 'Jazz'});
        expect(await h.shown('a', 'genre'), 'Jazz');

        await h.outbox.flush();

        expect(server().saved, [id]);
        await _expectSaved(h, server(), {
          'b': null,
          'a': 'Jazz',
          'c': 'Jazz',
          's': null,
        });
      });
    }

    test('reaches the tracks of another album that an earlier queued edit '
        'merged into it', () async {
      final h = app();
      await h.editAll(firstAlbum, ['b', 'a'], {'album': 'Evening'});
      await h.editAll(otherAlbum, ['c'], {'genre': 'Jazz'});
      await h.outbox.flush();
      await _expectSaved(h, server(), {
        'b': 'Jazz',
        'a': 'Jazz',
        'c': 'Jazz',
        's': null,
      });
    });

    test('goes before a later edit of a track that was moved into '
        'it', () async {
      final h = app();
      await h.editTrack('a', {'album': 'Evening'});
      await h.editAll(otherAlbum, ['c'], {'genre': 'Jazz'});
      await h.editTrack('a', {'genre': 'Folk'});
      await h.outbox.flush();
      await _expectSaved(h, server(), {
        'b': null,
        'a': 'Folk',
        'c': 'Jazz',
        's': null,
      });
    });

    test('reaches singles that another year moved to it, and not those of '
        'other years', () async {
      final h = app();
      server().add(placedTrack('t', (7, 'The Band'), (30, null)));
      server().tracks['t']!.fields['year'] = 1999;
      await h.sync();
      await h.editTrack('s', {'year': 1999});
      await h.editTrack('c', {'album': null, 'year': 1998});
      await h.editAll(
        const AlbumScope(artistId: 7, albumId: 30),
        ['t'],
        {'genre': 'Jazz'},
        revisions: {'t': 2},
      );
      await h.outbox.flush();
      expect(server().conflicts, 0);
      expect(server().valuesOf('genre'), {
        'b': null,
        'a': null,
        'c': null,
        's': 'Jazz',
        't': 'Jazz',
      });
    });
  });
}

void _laterMoveTests(_App app, _Server server) {
  for (final (name, target, listed, move) in [
    ('an album', otherAlbum, 'c', {'album': 'evening'}),
    (
      'an artist',
      const ArtistScope(artistId: 4),
      'q',
      {'album_artist': 'Quintet'},
    ),
  ]) {
    test('an edit of $name goes before a later edit that moves a track to it, '
        'and holds up no other move', () async {
      final h = app();
      server().add(placedTrack('q', (4, 'Quintet'), (1, 'Dawn')));
      await h.sync();
      await h.outbox.sendBatches(); // the sync leaves its own running
      final id = await h.editAll(
        target,
        [listed],
        {'genre': 'Jazz'},
        revisions: {'q': 2},
      );
      await h.editTrack('a', move);
      await h.editTrack('b', {'album': 'Elsewhere'});
      server().answerOnce(diskFull);
      await h.outbox.flush();
      expect(server().http.requestsMatching('PATCH'), ['PATCH /tracks/b']);

      await h.outbox.retry((await h.batchEntry(id)).id);
      // The edits behind it go after it.
      await h.outbox.flush();
      expect(server().conflicts, 0);
      expect(await h.entries(), isEmpty);
      expect(server().valuesOf(move.keys.single)['a'], move.values.single);
      expect(server().valuesOf('genre'), {
        for (final uuid in ['b', 'a', 'c', 's', 'q'])
          uuid: uuid == listed ? 'Jazz' : null,
      });
    });
  }
}

void _laterBatchTests(_App app, _Server server) {
  const quintet = ArtistScope(artistId: 4);
  for (final (name, first, later) in [
    (
      'an album goes before a later edit that merges another album into it',
      (EditOutboxHarness h) => h.editAll(otherAlbum, ['c'], {'genre': 'Jazz'}),
      (EditOutboxHarness h) =>
          h.editAll(firstAlbum, ['b', 'a'], {'album': 'Evening'}),
    ),
    (
      'an artist goes before a later one that gives another artist their name',
      (EditOutboxHarness h) =>
          h.editAll(quintet, ['q'], {'genre': 'Jazz'}, revisions: {'q': 2}),
      (EditOutboxHarness h) => h.rename(theBand, 'Quintet'),
    ),
    (
      'the name of an artist goes before a later edit that gives a track of '
          'another one the old name',
      (EditOutboxHarness h) => h.rename(quintet, 'Combo'),
      (EditOutboxHarness h) => h.editTrack('a', {'artist': 'Quintet'}),
    ),
    (
      'the name of an artist goes before a later edit that lists a track of '
          'another one under the new name',
      (EditOutboxHarness h) => h.rename(quintet, 'Combo'),
      (EditOutboxHarness h) => h.editTrack('a', {'album_artist': 'Combo'}),
    ),
  ]) {
    test('while the server saves it, an edit of $name', () async {
      final h = app();
      server().add(placedTrack('q', (4, 'Quintet'), (1, 'Dawn')));
      await h.sync();
      await h.outbox.sendBatches(); // the sync leaves its own running
      await first(h);
      await later(h);
      final running = server().acceptOnce();
      await h.outbox.flush();
      expect(server().batches, hasLength(1));
      expect(server().http.requestsMatching('PATCH'), isEmpty);

      running.save();
      await h.outbox.sendBatches();
      await h.outbox.flush();
      expect(server().conflicts, 0);
      expect(await h.entries(), isEmpty);
    });
  }
}

void _lookupTests() {
  test('the tracks that were moved into an album are looked up by their '
      'ids', () async {
    final recorder = SelectRecorder(capture: true);
    final db = testDatabase(interceptor: recorder);
    await seedLibrary(db, outboxLibrary);
    recorder.reset();
    expect(await db.tracksMovedInto(otherAlbum, syncedTo: 0), isEmpty);
    final lookup = recorder.statements.last;
    final steps = await db.planTextsOf(lookup);
    expect(steps, contains(startsWith('SEARCH t USING INDEX')));
    expect(steps, contains(startsWith('SEARCH tm USING INDEX')));
  });
}

void _artistTests(_App app, _Server server) {
  test('an edit of an artist reaches the tracks that own edits moved to them, '
      'and not an edited track of another artist of that name', () async {
    final h = app();
    server()
      ..add(placedTrack('q', (4, 'Quintet'), (1, 'Dawn')))
      ..add(placedTrack('z', (5, 'Other'), (6, 'Zero')));
    await h.sync();
    // Two artists have one name between two pages of a sync.
    await seedLibrary(h.db, [placedTrack('y', (6, 'Quintet'), (8, 'Yard'))]);
    await h.editTrack('y', {'title': 'Mine'});
    await h.editTrack('a', {'album_artist': 'quintet'});
    await h.editTrack('b', {'artist': 'Quintet'});
    const quintet = ArtistScope(artistId: 4);
    final id = await h.editAll(
      quintet,
      ['q'],
      {'genre': 'Jazz'},
      revisions: {'q': 2},
    );
    expect(await h.revisionsOf(id), {'q': (2, null), 'a': (1, null)});

    await h.outbox.flush();

    expect(server().conflicts, 0);
    expect(server().saved, [id]);
    expect(server().valuesOf('genre'), {
      'b': null,
      'a': 'Jazz',
      'c': null,
      's': null,
      'q': 'Jazz',
      'z': null,
    });
  });
}

/// The person's moves of tracks between two albums and their edits of either,
/// and what the library is to hold in the end.
class _Edits {
  _Edits(this.h, this._random);

  final EditOutboxHarness h;
  final Random _random;
  final albums = {'b': 'Morning', 'a': 'Morning', 'c': 'Evening'};
  final genres = <String, Object?>{'b': null, 'a': null, 'c': null};

  String _anyAlbum() => _random.nextBool() ? 'Morning' : 'Evening';

  Future<int> _revision(String uuid) async => (await h.track(uuid)).revision!;

  Future<void> moveOne() async {
    final uuid = albums.keys.elementAt(_random.nextInt(3));
    final name = _anyAlbum();
    await h.editTrack(uuid, {
      'album': name,
    }, baseRevision: await _revision(uuid));
    albums[uuid] = name;
  }

  /// Gives [genre] to an album, as far as this device lists it.
  Future<void> editOne(String genre) async {
    final name = _anyAlbum();
    final rows = await h.albumRows();
    for (final id in rows.keys.where((id) => rows[id]!.$1 == name)) {
      final listed = await _listedOn(id);
      await h.editAll(
        AlbumScope(artistId: 7, albumId: id),
        listed,
        {'genre': genre},
        revisions: {for (final uuid in listed) uuid: await _revision(uuid)},
      );
      genres.updateAll(
        (uuid, before) =>
            listed.contains(uuid) || albums[uuid] == name ? genre : before,
      );
    }
  }

  Future<List<String>> _listedOn(int albumId) async => [
    for (final row in await h.db.select(h.db.trackmetadata).get())
      if (row.albumId == albumId) row.uuidId,
  ];
}

void _propertyTests(_App app, _Server server) {
  for (final seed in [1, 2, 3, 4]) {
    test('through any mix of moves between two albums, edits of either, '
        'flushes and syncs no own edit is a conflict, and every track has the '
        'last genre it was given (seed $seed)', () async {
      final h = app();
      final random = Random(seed);
      final edits = _Edits(h, random);
      for (var step = 0; step < 40; step++) {
        switch (random.nextInt(5)) {
          case 0 || 1:
            await edits.moveOne();
          case 2 || 3:
            await edits.editOne('G$step');
          default:
            await h.sync();
            // The sync does not wait for the batches it sends.
            await h.outbox.sendBatches();
        }
      }
      await h.outbox.flush();
      await h.sync();
      expect(server().conflicts, 0);
      expect({...server().valuesOf('album')}..remove('s'), edits.albums);
      await _expectSaved(h, server(), {...edits.genres, 's': null});
    });
  }
}
