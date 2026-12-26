// Edits of a whole album or artist that wait while tracks are moved in and
// out: the order they are sent in, and which tracks they reach in the end.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';

const _quintet = ArtistScope(artistId: 4);

void main() {
  late EditServer server;
  late EditOutboxHarness h;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    server = EditServer()
      ..add(placedTrack('q', (4, 'Quintet'), (1, 'Yard')))
      ..add(placedTrack('z', (5, 'Other'), (6, 'Zero')))
      ..add(placedTrack('e', (7, 'The Band'), (2, 'Evening'), 1980));
    h = await EditOutboxHarness.onServer(testDatabase(), server);
    await h.sync();
    await h.outbox.sendBatches(); // the sync leaves its own running
  });

  _waitingTrackEditTests(() => h, () => server);
  _movedTogetherTests(() => h, () => server);
  _givenUpMoveTests(() => h, () => server);
  _refusedMoveTests(() => h, () => server);
  _dateTests(() => h, () => server);
  _refusedNameTests(() => h, () => server);
  _newNameTests(() => h, () => server);
  _takenRenameTests();
  _propertyTests(() => h, () => server);
}

typedef _App = EditOutboxHarness Function();
typedef _Server = EditServer Function();

const _revisions = {'q': 2, 'z': 3, 'e': 4};

/// [field] of [uuids] on the server, after a check that the device shows the
/// same.
Future<Map<String, Object?>> _saved(
  EditOutboxHarness h,
  EditServer server,
  String field,
  List<String> uuids,
) async {
  final onServer = server.valuesOf(field);
  final saved = {for (final uuid in uuids) uuid: onServer[uuid]};
  expect(
    {for (final uuid in uuids) uuid: await h.shown(uuid, field)},
    saved,
    reason: 'the device shows the $field the server has',
  );
  return saved;
}

/// The conflict of the one edit of track [uuid] is answered with "Take server".
Future<void> _takeServer(EditOutboxHarness h, String uuid) async {
  final entry = (await h.entries()).singleWhere((e) => e.uuidId == uuid);
  expect(entry.status, PendingEditStatus.conflicted);
  await h.outbox.resolveTakeServer(entry.id);
}

void _waitingTrackEditTests(_App app, _Server server) {
  for (final (name, queue, move) in [
    (
      'an album',
      (EditOutboxHarness h) => h.editAll(
        otherAlbum,
        ['c', 'e'],
        {'genre': 'Jazz'},
        revisions: _revisions,
      ),
      {'album': 'evening'},
    ),
    (
      'an artist',
      (EditOutboxHarness h) =>
          h.editAll(_quintet, ['q'], {'genre': 'Jazz'}, revisions: _revisions),
      {'album_artist': 'Quintet'},
    ),
    (
      'the name of an artist',
      (EditOutboxHarness h) => h.rename(_quintet, 'Combo'),
      {'artist': 'Quintet'},
    ),
  ]) {
    test('a track that has a waiting edit and is then moved goes after the '
        'waiting edit of $name it is moved to', () async {
      final h = app()..offline = true;
      await h.editTrack('a', {'title': 'New'});
      await queue(h);
      await h.editTrack('a', move);
      await h.editTrack('a', {'year': 1999});
      h.offline = false;

      await h.outbox.flush();

      expect(server().conflicts, 0);
      expect(await h.entries(), isEmpty);
      final MapEntry(:key, :value) = move.entries.single;
      expect(await _saved(h, server(), key, ['a']), {'a': value});
      expect(await _saved(h, server(), 'title', ['a']), {'a': 'New'});
      expect(await _saved(h, server(), 'year', ['a']), {'a': 1999});
      expect(server().valuesOf('genre')['a'], isNull);
    });
  }
}

void _movedTogetherTests(_App app, _Server server) {
  const band = ['b', 'a', 'c', 's', 'e'];

  test('a track that is given the new album artist of a whole artist goes '
      'after the open edit of that artist, and one that is given the old name '
      'does not wait', () async {
    final h = app();
    await h.editAll(theBand, band, {
      'album_artist': 'Solo',
    }, revisions: _revisions);
    server().http.changesStatus = 403;
    await h.outbox.flush();
    server().http.changesStatus = 200;
    final id = await h.editAll(theBand, band, {
      'genre': 'Jazz',
    }, revisions: _revisions);
    server().answerOnce(diskFull);
    await h.outbox.flush();
    expect(await h.entries(), hasLength(1));

    await h.editTrack('q', {'album_artist': 'solo'}, baseRevision: 2);
    await h.editTrack('z', {'album_artist': 'The Band'}, baseRevision: 3);
    server().answerOnce(diskFull);
    await h.outbox.flush();
    expect(server().http.requestsMatching('PATCH'), ['PATCH /tracks/z']);

    await h.outbox.retry((await h.batchEntry(id)).id);
    // The edits behind it go after it.
    await h.outbox.flush();
    expect(server().conflicts, 0);
    expect(await h.entries(), isEmpty);
    expect(await _saved(h, server(), 'album_artist', ['q']), {'q': 'solo'});
    expect(await _saved(h, server(), 'genre', [...band, 'q', 'z']), {
      for (final uuid in band) uuid: 'Jazz',
      'q': null,
      'z': null,
    });
  });

  test('a track that is moved to an album under its new artist goes after the '
      'open edit of the album, also before this device has read the '
      'move', () async {
    final h = app();
    await h.editAll(firstAlbum, ['b', 'a'], {'album_artist': 'Solo'});
    await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
    server().http.changesStatus = 403;
    await h.outbox.flush();
    expect(server().saved, hasLength(1));

    await h.editTrack('c', {'album_artist': 'Solo', 'album': 'Morning'});
    await h.outbox.flush();
    expect(server().http.requestsMatching('PATCH'), isEmpty);

    server().http.changesStatus = 200;
    await h.sync();
    await h.outbox.sendBatches();
    expect(server().conflicts, 0);
    expect(await h.entries(), isEmpty);
    expect(await _saved(h, server(), 'genre', ['b', 'a', 'c']), {
      'b': 'Jazz',
      'a': 'Jazz',
      'c': null,
    });
  });
}

void _givenUpMoveTests(_App app, _Server server) {
  test('a track whose move into an album is given up stays as the server has '
      'it when the album was renamed and edited since, unless another device '
      'moved it there too', () async {
    final h = app();
    await h.editTrack('a', {'album': 'Evening'});
    await h.editTrack('b', {'album': 'Evening', 'year': 1999});
    await h.editAll(
      otherAlbum,
      ['c', 'e'],
      {'album': 'Night'},
      revisions: _revisions,
    );
    await h.editAll(
      otherAlbum,
      ['c', 'e'],
      {'genre': 'Jazz'},
      revisions: _revisions,
    );
    server()
      ..change('a', {'title': 'Theirs'})
      ..change('b', {'album': 'Evening', 'title': 'Theirs too'});
    await h.outbox.flush();
    await _takeServer(h, 'a');
    await _takeServer(h, 'b');

    expect(server().conflicts, 2, reason: 'only the two moves');
    expect(await h.entries(), isEmpty);
    await h.sync();
    expect(await _saved(h, server(), 'album', ['a', 'b', 'c', 'e']), {
      'a': 'Morning',
      'b': 'Night',
      'c': 'Night',
      'e': 'Night',
    });
    expect(await _saved(h, server(), 'genre', ['a', 'b', 'c', 'e']), {
      'a': null,
      'b': 'Jazz',
      'c': 'Jazz',
      'e': 'Jazz',
    });
    expect(await _saved(h, server(), 'title', ['a']), {'a': 'Theirs'});
    expect(await h.foundTracks('Night'), {'b', 'c', 'e'});
  });

  test('the edit of an album reaches a track that left it, and not one whose '
      'move into it was given up', () async {
    final h = app();
    await h.editTrack('e', {'album': 'Elsewhere'}, baseRevision: 4);
    await h.editTrack('a', {'album': 'Evening'});
    await h.editAll(
      otherAlbum,
      ['c', 'e'],
      {'genre': 'Jazz'},
      revisions: _revisions,
    );
    server().change('a', {'title': 'Theirs'});
    await h.outbox.flush();
    await _takeServer(h, 'a');

    expect(server().conflicts, 1);
    expect(await h.entries(), isEmpty);
    expect(await _saved(h, server(), 'genre', ['a', 'c', 'e']), {
      'a': null,
      'c': 'Jazz',
      'e': 'Jazz',
    });
    expect(server().valuesOf('album')['e'], 'Elsewhere');
  });

  test('two tracks that an edit of their album moved to another one both stay '
      'when it is given up, also the one without a conflict', () async {
    final h = app();
    final move = await h.editAll(firstAlbum, ['b', 'a'], {'album': 'Evening'});
    await h.editAll(
      otherAlbum,
      ['c', 'e'],
      {'genre': 'Jazz'},
      revisions: _revisions,
    );
    server().change('b', {'title': 'Theirs'});
    await h.outbox.flush();
    await h.outbox.resolveTakeServer((await h.batchEntry(move)).id);

    expect(await h.entries(), isEmpty);
    expect(await _saved(h, server(), 'album', ['a', 'b']), {
      'a': 'Morning',
      'b': 'Morning',
    });
    expect(await _saved(h, server(), 'genre', ['a', 'b', 'c', 'e']), {
      'a': null,
      'b': null,
      'c': 'Jazz',
      'e': 'Jazz',
    });
  });
}

void _refusedMoveTests(_App app, _Server server) {
  test('a track whose move into an album is refused loses the values of the '
      'later edit of the album at once, and keeps its own later '
      'edit', () async {
    final h = app();
    await h.editTrack('a', {'album': 'Evening'});
    final id = await h.editAll(
      otherAlbum,
      ['c', 'e'],
      {'album': 'Night', 'genre': 'Jazz'},
      revisions: _revisions,
    );
    await h.editTrack('a', {'title': 'Mine'});
    server()
      ..patches.answerOnce((422, {'detail': 'Locked.'}))
      ..answerOnce(diskFull);
    await h.outbox.flush();

    expect((await h.batchEntry(id)).status, PendingEditStatus.pending);
    expect(await h.shown('c', 'genre'), 'Jazz');
    expect(await _saved(h, server(), 'album', ['a']), {'a': 'Morning'});
    expect(await _saved(h, server(), 'genre', ['a']), {'a': null});
    expect(await _saved(h, server(), 'title', ['a']), {'a': 'Mine'});

    await h.outbox.retry((await h.batchEntry(id)).id);
    expect(server().conflicts, 0);
    expect(await _saved(h, server(), 'album', ['a', 'c']), {
      'a': 'Morning',
      'c': 'Night',
    });
  });
}

void _dateTests(_App app, _Server server) {
  test('a single that a new date moves to the singles of another year goes '
      'after the waiting edit of those, also with an edit of it waiting before '
      'them', () async {
    server()
      ..add(placedTrack('x', (7, 'The Band'), (12, null), 1980))
      ..change('x', {'year': 1980, 'date': '1980'});
    final h = app();
    await h.sync();
    await h.outbox.sendBatches();
    final x = (await h.track('x')).revision!;
    final singlesOf1980 = AlbumScope(
      artistId: 7,
      albumId: server().tracks['x']!.albumId,
    );
    h.offline = true;
    await h.editTrack('s', {'title': 'New'});
    await h.editAll(
      singlesOf1980,
      ['x'],
      {'genre': 'Jazz'},
      revisions: {'x': x},
    );
    await h.editTrack('s', {'date': '1980-05-01'});
    h.offline = false;

    await h.outbox.flush();

    expect(server().conflicts, 0);
    expect(await h.entries(), isEmpty);
    expect(await _saved(h, server(), 'year', ['s', 'x']), {
      's': 1980,
      'x': 1980,
    });
    expect(await _saved(h, server(), 'title', ['s']), {'s': 'New'});
    expect(await _saved(h, server(), 'genre', ['s', 'x']), {
      's': null,
      'x': 'Jazz',
    });
  });

  test('a single whose new date is refused leaves the later edit of the '
      'singles of that year', () async {
    server()
      ..add(placedTrack('x', (7, 'The Band'), (12, null), 1980))
      ..change('x', {'year': 1980, 'date': '1980'});
    final h = app();
    await h.sync();
    await h.outbox.sendBatches();
    final x = (await h.track('x')).revision!;
    final singlesOf1980 = AlbumScope(
      artistId: 7,
      albumId: server().tracks['x']!.albumId,
    );
    await h.editTrack('s', {'date': '1980-05-01'});
    await h.editAll(
      singlesOf1980,
      ['x', 's'],
      {'genre': 'Jazz'},
      revisions: {'x': x, 's': (await h.track('s')).revision!},
    );
    server().patches.answerOnce((422, {'detail': 'Locked.'}));

    await h.outbox.flush();

    expect(server().conflicts, 0);
    expect(await _saved(h, server(), 'genre', ['s', 'x']), {
      's': null,
      'x': 'Jazz',
    });
  });
}

void _refusedNameTests(_App app, _Server server) {
  const band = ['b', 'a', 'c', 's', 'e'];

  test('a track that was refused for an artist is left alone by the later new '
      'name of that artist and the edit after it', () async {
    final h = app();
    await h.editTrack('a', {'artist': 'Quintet', 'album_artist': 'Quintet'});
    await h.rename(_quintet, 'Combo');
    await h.editAll(_quintet, ['q'], {'genre': 'Jazz'}, revisions: _revisions);
    server().patches.answerOnce((422, {'detail': 'Locked.'}));
    await h.outbox.flush();

    expect(server().conflicts, 0);
    expect((await h.entries()).single.uuidId, 'a');
    expect(await _saved(h, server(), 'artist', ['a', 'q']), {
      'a': 'The Band',
      'q': 'Combo',
    });
    expect(await _saved(h, server(), 'genre', ['a', 'q']), {
      'a': null,
      'q': 'Jazz',
    });
  });

  test('an artist whose new name is refused keeps all their tracks in the '
      'edit after it, but not one that was refused for that name', () async {
    final h = app();
    await h.rename(theBand, 'Octet');
    await h.editTrack('q', {
      'artist': 'Octet',
      'album_artist': 'Octet',
    }, baseRevision: 2);
    await h.editAll(theBand, band, {'genre': 'Jazz'}, revisions: _revisions);
    await h.rename(theBand, 'Nonet');
    const locked = (422, {'detail': 'Locked.'});
    server()
      ..patches.answerOnce(locked)
      ..answerOnce(locked);
    await h.outbox.flush();

    expect(server().conflicts, 0);
    expect(server().http.requestsMatching('PATCH'), ['PATCH /tracks/q']);
    expect(
      [for (final entry in await h.entries()) entry.status],
      [PendingEditStatus.rejected, PendingEditStatus.rejected],
    );
    expect(await _saved(h, server(), 'genre', [...band, 'q']), {
      for (final uuid in band) uuid: 'Jazz',
      'q': null,
    });
    expect(await _saved(h, server(), 'artist', [...band, 'q']), {
      for (final uuid in band) uuid: 'Nonet',
      'q': 'Quintet',
    });
  });
}

/// The requests that write, in the order the server got them.
List<String> _writes(EditServer server) => [
  for (final request in server.http.requests)
    if (request.startsWith('PATCH') || request.startsWith('POST')) request,
];

const _batch = 'POST /tracks/batch-edit';

/// Expects 'q' and [uuid] in one album of the one artist the rename was of.
void _expectWithQ(EditServer server, String uuid) {
  expect(server.merges, isEmpty);
  expect(server.tracks['q']!.artistId, 4);
  expect(server.tracks[uuid]!.artistId, 4);
  expect(server.tracks[uuid]!.albumId, server.tracks['q']!.albumId);
}

void _newNameTests(_App app, _Server server) {
  const combo = {'artist': 'Combo', 'album_artist': 'Combo', 'album': 'Yard'};
  for (final (name, titled, writes) in [
    ('', false, [_batch, 'PATCH /tracks/z']),
    (
      ', while its title edit from before goes first',
      true,
      ['PATCH /tracks/z', _batch, 'PATCH /tracks/z'],
    ),
  ]) {
    test('a track that gets the new name of an artist whose rename waits '
        'goes after the rename$name', () async {
      final h = app()..offline = true;
      if (titled) {
        await h.editTrack('z', {'title': 'Mine'}, baseRevision: 3);
      }
      await h.rename(_quintet, 'Combo');
      await h.editTrack('z', combo, baseRevision: 3);
      h.offline = false;

      await h.outbox.flush();

      expect(_writes(server()), writes);
      expect(await h.entries(), isEmpty);
      expect(server().conflicts, 0);
      expect(server().valuesOf('title')['z'], titled ? 'Mine' : 'Title z');
      _expectWithQ(server(), 'z');
    });
  }

  test('a track that left an artist and gets their new name is not joined to '
      'the edit that moved it away', () async {
    final h = app();
    server().add(placedTrack('p', (4, 'Quintet'), (1, 'Yard')));
    await h.sync();
    await h.outbox.sendBatches(); // the sync leaves its own running
    h.offline = true;
    await h.editTrack('q', {
      'artist': 'Other',
      'album_artist': 'Other',
    }, baseRevision: 2);
    await h.rename(_quintet, 'Combo');
    await h.editTrack('q', {
      'artist': 'Combo',
      'album_artist': 'Combo',
    }, baseRevision: 2);
    h.offline = false;

    await h.outbox.flush();

    expect(await h.entries(), isEmpty);
    expect(server().conflicts, 0);
    _expectWithQ(server(), 'p');
  });

  test('behind a merge the person agreed to, only an edit that moves a track '
      'to the new name waits', () async {
    final h = app();
    server().add(placedTrack('p', (4, 'Quintet'), (1, 'Yard')));
    await h.sync();
    await h.outbox.sendBatches(); // the sync leaves its own running
    h.offline = true;
    await h.rename(theBand, 'Quintet');
    await h.editTrack('z', {
      'artist': 'Quintet',
      'album_artist': 'Quintet',
      'album': 'Morning',
    }, baseRevision: 3);
    await h.editTrack('q', {'year': 1999}, baseRevision: 2);
    // Already by Quintet, but into an album the merge brings along.
    await h.editTrack('p', {'album': 'Morning'}, baseRevision: 5);
    h.offline = false;
    final running = server().acceptOnce();

    await h.outbox.flush();
    expect(server().http.requestsMatching('PATCH'), ['PATCH /tracks/q']);

    running.save();
    await h.outbox.sendBatches();
    await h.outbox.flush();
    expect(server().http.requestsMatching('PATCH'), [
      'PATCH /tracks/q',
      'PATCH /tracks/z',
      'PATCH /tracks/p',
    ]);
    expect(await h.entries(), isEmpty);
    expect(server().conflicts, 0);
  });
}

void _takenRenameTests() {
  test('taking the new name of an artist for sending rebuilds the search '
      'entries of artists and albums once', () async {
    final log = StatementLog();
    final db = testDatabase(interceptor: log);
    final h = await EditOutboxHarness.seeded(db);
    final id = await h.rename(theBand, 'Octet');
    await h.editAll(firstAlbum, ['b', 'a'], {'album': 'Dawn'});
    log.statements.clear();

    final taken = await db.takeBatchToSend(
      leavingOut: const {},
      syncedTo: 1,
      syncedFor: const {},
    );

    expect((taken! as ReadyBatch).batch.batchId, id);
    expect(
      log.countMatching((sql) => sql.contains("VALUES('delete-all')")),
      2,
      reason: 'one for artists, one for albums',
    );
    expect(await h.foundArtists('Octet'), {7});
    expect(await h.foundAlbums('Dawn'), {3});
  });
}

/// The person's edits of three tracks in two albums, and what the library is
/// to hold in the end. The server refuses every move of the track [refused].
class _Edits {
  _Edits(this.h, this._random);

  final EditOutboxHarness h;
  final Random _random;
  final albums = {'b': 'Morning', 'a': 'Morning', 'c': 'Evening'};
  final genres = <String, Object?>{'b': null, 'a': null, 'c': null};
  String? refused;

  String _anyTrack() => albums.keys.elementAt(_random.nextInt(3));
  String _anyAlbum() => _random.nextBool() ? 'Morning' : 'Evening';

  Future<int> _revision(String uuid) async => (await h.track(uuid)).revision!;

  Future<void> _edit(String uuid, Map<String, Object?> values) async =>
      h.editTrack(uuid, values, baseRevision: await _revision(uuid));

  Future<void> _editAlbum(String name, String genre) async {
    final rows = await h.db.select(h.db.trackmetadata).get();
    final albumRows = await h.albumRows();
    for (final id in albumRows.keys.where((id) => albumRows[id]!.$1 == name)) {
      final listed = [
        for (final row in rows)
          if (row.albumId == id) row.uuidId,
      ];
      await h.editAll(
        AlbumScope(artistId: 7, albumId: id),
        listed,
        {'genre': genre},
        revisions: {for (final uuid in listed) uuid: await _revision(uuid)},
      );
      genres.updateAll(
        (uuid, before) =>
            listed.contains(uuid) || (uuid != refused && albums[uuid] == name)
            ? genre
            : before,
      );
    }
  }

  /// Some edits without a connection.
  Future<void> makeSome(String round) async {
    refused = _random.nextBool() ? _anyTrack() : null;
    final home = albums[refused];
    for (var step = 0; step < 12; step++) {
      switch (_random.nextInt(4)) {
        case 0:
          await _edit(_anyTrack(), {'title': 'T$round$step'});
        case 1 || 2:
          final (uuid, album) = (_anyTrack(), _anyAlbum());
          await _edit(uuid, {'album': album});
          albums[uuid] = album;
        default:
          await _editAlbum(_anyAlbum(), 'G$round$step');
      }
    }
    if (home != null) albums[refused!] = home;
  }
}

void _propertyTests(_App app, _Server server) {
  for (final seed in [1, 2, 3]) {
    test('through any mix of titles, moves, some of them refused, and edits of '
        'two albums no own edit is a conflict, and an album edit reaches just '
        'the tracks that were there (seed $seed)', () async {
      final h = app();
      server().delete('e');
      await h.sync();
      await h.outbox.sendBatches();
      final edits = _Edits(h, Random(seed));
      final patch = server().http.onPatchTrack;
      server().http.onPatchTrack = (uuid, body) =>
          uuid == edits.refused && body.containsKey('album')
          ? (422, {'detail': 'Locked.'})
          : patch(uuid, body);
      for (var round = 0; round < 12; round++) {
        await edits.makeSome('$round.');
        await h.outbox.flush();
        for (final entry in await h.entries()) {
          expect(entry.status, PendingEditStatus.rejected);
          await h.outbox.dismissRejected(entry.id);
        }
        await h.sync();
        await h.outbox.sendBatches();
        const uuids = ['b', 'a', 'c'];
        expect(server().conflicts, 0);
        expect(await _saved(h, server(), 'album', uuids), edits.albums);
        expect(await _saved(h, server(), 'genre', uuids), edits.genres);
      }
    });
  }
}
