// Tracks whose move to another artist is refused or given up while a new name
// of the artist they had waits: they get it, on each tag that has the old one.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/services/track_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/query_probes.dart';
import '../helpers/test_database.dart';

const _quintet = ArtistScope(artistId: 4);
const _locked = (422, {'detail': 'Locked.'});
const _toOther = {'artist': 'Other', 'album_artist': 'Other'};
const _toSolo = {'artist': 'Solo', 'album_artist': 'Solo'};

void main() {
  late EditServer server;
  late EditOutboxHarness h;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    server = EditServer()
      ..add(placedTrack('q', (4, 'Quintet'), (1, 'Yard')))
      ..add(placedTrack('r', (4, 'Quintet'), (8, 'Attic')))
      ..add(placedTrack('z', (5, 'Other'), (6, 'Zero')));
    h = await _started(testDatabase(), server);
  });

  _refusedMoveTests(() => h, () => server);
  _mergeNameTests(() => h, () => server);
  _givenUpMoveTests(() => h, () => server);
  _answeredMoveTests(() => h, () => server);
  _oneTagTests(() => h, () => server);
  _readOnceTests(() => h, () => server);
  _rebuildTests();
  _stoppedRunTests(() => h, () => server);
  _stoppedSearchTests(() => h, () => server);
  _manyTracksTests(() => h, () => server);
  _propertyTests(() => h, () => server);
}

typedef _App = EditOutboxHarness Function();
typedef _Server = EditServer Function();

/// Artist and album artist of a track.
typedef _Tags = (Object?, Object?);

Future<EditOutboxHarness> _started(AppDatabase db, EditServer server) async {
  final h = await EditOutboxHarness.onServer(db, server);
  await h.sync();
  await h.outbox.sendBatches(); // the sync leaves its own running
  return h;
}

extension on EditOutboxHarness {
  /// An edit of [uuid] as this device has it now.
  Future<void> edit(String uuid, Map<String, Object?> values) async =>
      editTrack(uuid, values, baseRevision: (await track(uuid)).revision);

  Future<Map<String, _Tags>> tagsOf(Iterable<String> uuids) async => {
    for (final uuid in uuids)
      uuid: (await shown(uuid, 'artist'), await shown(uuid, 'album_artist')),
  };
}

extension on EditServer {
  Map<String, _Tags> tagsOf(Iterable<String> uuids) => {
    for (final uuid in uuids)
      uuid: (valuesOf('artist')[uuid], valuesOf('album_artist')[uuid]),
  };
}

const _bothCombo = {'q': ('Combo', 'Combo'), 'r': ('Combo', 'Combo')};

void _refusedMoveTests(_App app, _Server server) {
  for (final (name, move) in [
    ('both its artist names', _toOther),
    ('its Artist alone', {'artist': 'Other'}),
    ('its Album artist alone', {'album_artist': 'Other'}),
  ]) {
    test(
      'a track that is refused another artist for $name gets the later new '
      'name of the artist it stays with, at once and on the server',
      () async {
        final h = app();
        await h.edit('q', move);
        final id = await h.rename(_quintet, 'Combo');
        server()
          ..patches.answerOnce(_locked)
          ..answerOnce(diskFull);
        await h.outbox.flush();

        expect(await h.tagsOf(['q', 'r']), _bothCombo);
        expect(await h.foundTracks('Combo'), {'q', 'r'});

        await h.outbox.retry((await h.batchEntry(id)).id);
        expect(server().conflicts, 0);
        expect(
          [for (final e in await h.entries()) (e.uuidId, e.status)],
          [('q', PendingEditStatus.rejected)],
        );
        expect(server().tagsOf(['q', 'r']), _bothCombo);
        expect(await h.tagsOf(['q', 'r']), _bothCombo);
      },
    );
  }

  test('a new name of an artist does not wait behind a move that was refused '
      'before it, and reaches a track refused after it', () async {
    final h = app();
    server().add(placedTrack('p', (4, 'Quintet'), (1, 'Yard')));
    await h.sync();
    await h.outbox.sendBatches();
    await h.refuse(
      await h.editAll(const AlbumScope(artistId: 4, albumId: 1), [
        'q',
        'p',
      ], _toOther),
    );
    await h.edit('q', _toSolo);
    await h.outbox.flush();
    await h.edit('r', _toOther);
    await h.rename(_quintet, 'Combo');
    server().patches.answerOnce(_locked);
    await h.outbox.flush();

    const expected = {
      'q': ('Solo', 'Solo'),
      'p': ('Combo', 'Combo'),
      'r': ('Combo', 'Combo'),
    };
    expect(server().conflicts, 0);
    expect(server().tagsOf(['q', 'p', 'r']), expected);
    expect(await h.tagsOf(['q', 'p', 'r']), expected);
  });

  test('a track that comes back to an artist gets the last of two later new '
      'names, and one that comes back to another artist gets none', () async {
    final h = app();
    await h.edit('q', _toOther);
    await h.edit('z', _toSolo);
    await h.rename(_quintet, 'Combo');
    await h.rename(_quintet, 'Trio');
    server()
      ..patches.answerOnce(_locked)
      ..patches.answerOnce(_locked);
    await h.outbox.flush();

    const expected = {
      'q': ('Trio', 'Trio'),
      'r': ('Trio', 'Trio'),
      'z': ('Other', 'Other'),
    };
    expect(server().conflicts, 0);
    expect(server().tagsOf(['q', 'r', 'z']), expected);
    expect(await h.tagsOf(['q', 'r', 'z']), expected);
  });

  test('a track that came back to an artist has the old name again when the '
      'new one is refused too', () async {
    final h = app();
    await h.edit('q', _toOther);
    await h.rename(_quintet, 'Combo');
    server()
      ..patches.answerOnce(_locked)
      ..answerOnce(_locked);
    await h.outbox.flush();

    expect(
      {
        for (final track in server().batches.single['tracks'] as List)
          (track as Map)['uuid_id'],
      },
      {'q', 'r'},
    );
    expect(await h.tagsOf(['q', 'r']), {
      'q': ('Quintet', 'Quintet'),
      'r': ('Quintet', 'Quintet'),
    });
    expect(await h.foundTracks('Combo'), isEmpty);
  });
}

void _mergeNameTests(_App app, _Server server) {
  for (final (name, move) in [
    ('both its artist names', _toSolo),
    ('its Artist alone', {'artist': 'Solo'}),
  ]) {
    test(
      'a track that is refused another artist for $name shows the album name '
      'that a later merge of its artist gives',
      () async {
        final h = app();
        server().add(placedTrack('y', (5, 'Other'), (12, 'Yard')));
        await h.sync();
        await h.outbox.sendBatches();
        await h.edit('q', move);
        await h.rename(_quintet, 'Other');
        server()
          ..patches.answerOnce(_locked)
          ..answerOnce(diskFull);
        await h.outbox.flush();

        expect(await h.tagsOf(['q']), {'q': ('Other', 'Other')});
        expect(await h.shown('q', 'album'), 'Yard (Quintet)');
        expect(await h.shown('y', 'album'), 'Yard');
      },
    );
  }

  const other = ArtistScope(artistId: 5);
  for (final (name, before, after, album) in [
    (
      'after two new names of its artist, the second a merge',
      const <(ArtistScope, String)>[],
      [(_quintet, 'Combo'), (_quintet, 'Other')],
      'Yard (Combo)',
    ),
    (
      'after its artist got the name that another one gave up',
      const <(ArtistScope, String)>[],
      [(other, 'Free'), (_quintet, 'Other')],
      'Yard',
    ),
    (
      'after its artist got the name that another one had given up before',
      [(other, 'Free')],
      [(_quintet, 'Other')],
      'Yard',
    ),
  ]) {
    test('a track that is refused another artist has the album name of the '
        'other tracks of its album $name', () async {
      final h = app();
      server()
        ..add(placedTrack('y', (5, 'Other'), (12, 'Yard')))
        ..add(placedTrack('p', (4, 'Quintet'), (1, 'Yard')));
      await h.sync();
      await h.outbox.sendBatches();
      for (final (artist, newName) in before) {
        await h.rename(artist, newName);
      }
      await h.edit('q', _toSolo);
      for (final (artist, newName) in after) {
        await h.rename(artist, newName);
      }
      server()
        ..patches.answerOnce(_locked)
        ..answerOnce(diskFull);
      await h.outbox.flush();

      expect(await h.tagsOf(['q']), {'q': ('Other', 'Other')});
      expect(await h.shown('p', 'album'), album);
      expect(await h.shown('q', 'album'), album);
      expect((await h.albumRows())[1], (album, null));
    });
  }
}

void _givenUpMoveTests(_App app, _Server server) {
  test(
    'the new name of an artist waits while the person is asked about a track '
    'that was moved away, which gets the name when they give the move '
    'up',
    () async {
      final h = app();
      await h.edit('q', _toOther);
      await h.rename(_quintet, 'Combo');
      server().change('q', {'title': 'Theirs'});
      await h.outbox.flush();
      expect(server().batches, isEmpty);

      await h.outbox.resolveTakeServer((await h.entries()).first.id);
      expect(server().conflicts, 1, reason: 'only the one of the move');
      expect(await h.entries(), isEmpty);
      expect(server().tagsOf(['q', 'r']), _bothCombo);
      expect(await h.tagsOf(['q', 'r']), _bothCombo);
      expect(await h.shown('q', 'title'), 'Theirs');
    },
  );

  test('all tracks of an album that was moved away get the later new name of '
      'their artist when the move is given up, also those without a '
      'conflict', () async {
    final h = app();
    server().add(placedTrack('p', (4, 'Quintet'), (1, 'Yard')));
    await h.sync();
    await h.outbox.sendBatches();
    final move = await h.editAll(
      const AlbumScope(artistId: 4, albumId: 1),
      ['q', 'p'],
      _toOther,
      revisions: {
        for (final uuid in ['q', 'p']) uuid: (await h.track(uuid)).revision!,
      },
    );
    await h.rename(_quintet, 'Combo');
    server().change('q', {'title': 'Theirs'});
    await h.outbox.flush();
    await h.outbox.resolveTakeServer((await h.batchEntry(move)).id);

    const expected = {..._bothCombo, 'p': ('Combo', 'Combo')};
    expect(server().conflicts, 1, reason: 'only the one of the move');
    expect(await h.entries(), isEmpty);
    expect(server().tagsOf(['q', 'r', 'p']), expected);
    expect(await h.tagsOf(['q', 'r', 'p']), expected);
  });
}

void _answeredMoveTests(_App app, _Server server) {
  /// Another device changed q, so its move to another artist asks the person,
  /// and the new name of the artist it had waits.
  Future<void> askAboutMove(EditOutboxHarness h) async {
    await h.edit('q', _toOther);
    await h.rename(_quintet, 'Combo');
    server().change('q', {'title': 'Theirs'});
    await h.outbox.flush();
    expect(server().batches, isEmpty);
  }

  Set<Object?> sentWithRename() => {
    for (final track in server().batches.single['tracks'] as List)
      (track as Map)['uuid_id'],
  };

  test('a track in conflict that the person gives its old artist again is '
      'renamed with them, and then has the name the person typed', () async {
    final h = app();
    await askAboutMove(h);
    await h.edit('q', {'artist': 'Quintet', 'album_artist': 'Quintet'});
    await h.outbox.flush();

    const expected = {'q': ('Quintet', 'Quintet'), 'r': ('Combo', 'Combo')};
    expect(server().conflicts, 1, reason: 'only the one of the move');
    expect(sentWithRename(), {'q', 'r'});
    expect(await h.entries(), isEmpty);
    expect(server().tagsOf(['q', 'r']), expected);
    expect(await h.tagsOf(['q', 'r']), expected);
  });

  test('a track in conflict that is then refused a third artist has the later '
      'new name of the artist it stays with', () async {
    final h = app();
    await askAboutMove(h);
    await h.edit('q', _toSolo);
    expect(await h.tagsOf(['q']), {'q': ('Solo', 'Solo')});
    server().patches.answerOnce(_locked);
    await h.outbox.flush();

    expect(server().conflicts, 1, reason: 'only the one of the move');
    expect(sentWithRename(), {'q', 'r'});
    expect(
      [for (final e in await h.entries()) (e.uuidId, e.status)],
      [('q', PendingEditStatus.rejected)],
    );
    expect(server().tagsOf(['q', 'r']), _bothCombo);
    expect(await h.tagsOf(['q', 'r']), _bothCombo);
  });

  test('a new artist for a track in conflict goes behind the later new name of '
      'its old artist, also with an edit of it waiting before', () async {
    final h = app();
    await h.edit('q', _toOther);
    server().change('q', {'genre': 'Theirs'});
    await h.outbox.flush();
    await h.edit('q', {'title': 'Mine'});
    await h.rename(_quintet, 'Combo');
    await h.edit('q', _toSolo);
    await h.syncTracks([
      placedTrack('q', (4, 'Quintet'), (1, 'Yard')),
    ], revision: server().tracks['q']!.revision);
    expect(await h.tagsOf(['q']), {'q': ('Solo', 'Solo')});
    await h.outbox.flush();

    const expected = {'q': ('Solo', 'Solo'), 'r': ('Combo', 'Combo')};
    expect(server().conflicts, 1, reason: 'only the one of the move');
    expect(await h.entries(), isEmpty);
    expect(server().tagsOf(['q', 'r']), expected);
    expect(await h.tagsOf(['q', 'r']), expected);
    expect(server().valuesOf('title')['q'], 'Mine');
  });
}

void _oneTagTests(_App app, _Server server) {
  test('a track that was refused an artist as Artist and has them as Album '
      'artist shows their later new name only there', () async {
    final h = app();
    server().change('a', {'album_artist': 'Quintet'});
    await h.sync();
    await h.outbox.sendBatches();
    await h.edit('a', {'artist': 'Quintet'});
    final id = await h.rename(_quintet, 'Combo');
    await h.edit('a', {'title': 'Mine'});
    server()
      ..patches.answerOnce(_locked)
      ..answerOnce(diskFull);
    await h.outbox.flush();

    const expected = {'a': ('The Band', 'Combo')};
    expect(await h.tagsOf(['a']), expected);
    expect(await h.foundTracks('Combo'), {'q', 'r'});

    await h.outbox.retry((await h.batchEntry(id)).id);
    expect(server().conflicts, 0);
    expect(server().tagsOf(['a']), expected);
    expect(await h.tagsOf(['a']), expected);
    expect(server().valuesOf('title')['a'], 'Mine');
  });
}

/// How often the search entries of artists and albums are rebuilt while the
/// person takes the server's version of [count] tracks. The edit they give up
/// names an artist whose new name waits.
Future<int> _rebuildsOfTakeServer(int count) async {
  final log = StatementLog();
  final uuids = [for (var i = 0; i < count; i++) 't$i'];
  final server = EditServer()
    ..add(placedTrack('q', (4, 'Quintet'), (1, 'Yard')));
  for (final uuid in uuids) {
    server.add(placedTrack(uuid, (8, 'Big'), (20, 'Long')));
  }
  final h = await _started(testDatabase(interceptor: log), server);
  final move = await h.editAll(
    const AlbumScope(artistId: 8, albumId: 20),
    uuids,
    {'artist': 'Quintet', 'album_artist': 'Quintet'},
    revisions: {for (final u in uuids) u: (await h.track(u)).revision!},
  );
  final rename = await h.rename(_quintet, 'Combo');
  for (final uuid in uuids) {
    server.change(uuid, {'title': 'Theirs'});
  }
  await h.outbox.flush();
  // What the conflict read is not counted.
  server.http.requests.clear();
  server.http.lookedUp.clear();
  server.answerOnce(diskFull);
  log.statements.clear();

  await h.outbox.resolveTakeServer((await h.batchEntry(move)).id);

  final rebuilt = log.countMatching(
    (sql) => sql.contains("VALUES('delete-all')"),
  );
  expect((await h.entries()).single.batchId, rename);
  expect((await h.revisionsOf(rename)).keys, ['q']);
  expect(server.http.lookedUp, hasLength(count));
  expect(await h.tagsOf(uuids), {for (final u in uuids) u: ('Big', 'Big')});
  expect(await h.shown(uuids.last, 'title'), 'Theirs');
  expect(await h.foundArtists('Combo'), {4});
  return rebuilt;
}

void _readOnceTests(_App app, _Server server) {
  test(
    "a track of two edits that were given up is read once, and an edit whose "
    'track cannot be read now is finished later',
    () async {
      final h = app();
      final album = await h.editAll(firstAlbum, ['b', 'a'], {'genre': 'Jazz'});
      await h.editTrack('a', {'title': 'Mine'});
      await h.editTrack('c', {'title': 'Mine too'});
      final [first, second, third] = await h.entries();
      expect(first.batchId, album);
      await h.db.setBatchInConflict(first.id, {'b': 1, 'a': 1});
      await h.db.setTrackEditInConflict(second.id, 1);
      await h.db.setTrackEditInConflict(third.id, 1);
      h.offline = true;
      for (final entry in [first, second, third]) {
        await h.outbox.resolveTakeServer(entry.id);
      }
      h.offline = false;
      server().change('a', {'album': 'Renewed'});
      final read = server().http.onGetTrack;
      server().http.onGetTrack = (uuid) =>
          uuid == 'c' ? serverBusy : read(uuid);

      // A busy answer for one track keeps those asked for with it.
      await h.outbox.retryTakeServerResolutions();
      expect(await h.entries(), hasLength(3));

      server().http.onGetTrack = read;
      server().http.lookedUp.clear();
      await h.outbox.retryTakeServerResolutions();
      expect(server().http.lookedUp.where((u) => u == 'a'), hasLength(1));
      expect(await h.entries(), isEmpty);
      expect(await h.shown('a', 'title'), 'Noon');
      expect(await h.shown('a', 'genre'), isNull);
      expect(await h.foundAlbums('Renewed'), hasLength(1));
      expect(await h.shown('c', 'title'), 'Dusk');
    },
  );
}

void _rebuildTests() {
  test(
    "taking the server's version of 50 tracks of an edit rebuilds the search "
    'entries of artists and albums as often as of 5',
    () async {
      expect(await _rebuildsOfTakeServer(50), await _rebuildsOfTakeServer(5));
    },
  );

  test(
    "taking the server's version of more tracks than are finished together "
    'rebuilds the search entries of artists and albums once for each group',
    () async {
      expect(
        await _rebuildsOfTakeServer(2 * TracksApi.lookupLimit + 1),
        // Two groups more, each with a statement for artists and one for
        // albums.
        await _rebuildsOfTakeServer(5) + 2 * 2,
      );
    },
  );
}

const _longAlbum = AlbumScope(artistId: 8, albumId: 20);

/// The person's genre 'Jazz' for [_longAlbum] with the tracks [uuids], each of
/// which another device gave [theirs]: in conflict. The batch's id.
Future<String> _longAlbumConflict(
  EditOutboxHarness h,
  EditServer server,
  List<String> uuids,
  Map<String, Object?> theirs,
) async {
  for (final uuid in uuids) {
    server.add(placedTrack(uuid, (8, 'Big'), (20, 'Long')));
  }
  await h.sync();
  await h.outbox.sendBatches();
  final edit = await h.editAll(
    _longAlbum,
    uuids,
    {'genre': 'Jazz'},
    revisions: {for (final u in uuids) u: (await h.track(u)).revision!},
  );
  for (final uuid in uuids) {
    server.change(uuid, theirs);
  }
  await h.outbox.flush();
  // What the conflict read is not counted.
  server.http.requests.clear();
  server.http.lookedUp.clear();
  return edit;
}

/// Takes the server's version of the batch [edit], and the app is gone while
/// the first track after a whole group is read. The app started again.
Future<EditOutboxHarness> _stopAfterFirstGroup(
  EditOutboxHarness h,
  EditServer server,
  String edit,
) async {
  final http = server.http;
  final read = http.onGetTrack;
  var isGone = false;
  http.onGetTrack = (uuid) {
    if (http.lookedUp.length > TracksApi.lookupLimit) {
      h.container.dispose();
      isGone = true;
    }
    return read(uuid);
  };
  final id = (await h.batchEntry(edit)).id;
  await h.outbox.resolveTakeServer(id);
  expect(isGone, isTrue, reason: 'the app is gone while the answer comes');
  http.onGetTrack = read;
  http.lookedUp.clear();
  return EditOutboxHarness.online(h.db, server);
}

void _stoppedRunTests(_App app, _Server server) {
  test("an app that is stopped while it takes the server's version of many "
      'tracks does not read those it has finished again', () async {
    final h = app();
    final uuids = [for (var i = 0; i < TracksApi.lookupLimit + 3; i++) 't$i'];
    final edit = await _longAlbumConflict(h, server(), uuids, {
      'title': 'Theirs',
    });
    final restarted = await _stopAfterFirstGroup(h, server(), edit);
    expect(await restarted.revisionsOf(edit), hasLength(3));

    await restarted.outbox.retryTakeServerResolutions();
    expect(server().http.lookedUp, hasLength(3));
    expect(await restarted.entries(), isEmpty);
    for (final uuid in [uuids.first, uuids.last]) {
      expect(await restarted.shown(uuid, 'title'), 'Theirs');
      expect(await restarted.shown(uuid, 'genre'), isNull);
    }
  });
}

void _stoppedSearchTests(_App app, _Server server) {
  test('the search finds the album and artist that the server moved many '
      "tracks to, also when the app is stopped while it takes the server's "
      'version of them', () async {
    final h = app();
    final uuids = [for (var i = 0; i < TracksApi.lookupLimit + 1; i++) 't$i'];
    final edit = await _longAlbumConflict(h, server(), uuids, {
      'artist': 'Fresh',
      'album_artist': 'Fresh',
      'album': 'Newer',
    });
    final restarted = await _stopAfterFirstGroup(h, server(), edit);
    final moved = server().tracks[uuids.first]!;
    expect(await restarted.foundAlbums('Newer'), {moved.albumId});
    expect(await restarted.foundArtists('Fresh'), {moved.artistId});

    await restarted.outbox.retryTakeServerResolutions();
    expect(await restarted.entries(), isEmpty);
    expect(await restarted.foundAlbums('Newer'), {moved.albumId});
    expect(await restarted.foundAlbums('Long'), isEmpty);
    expect(await restarted.foundArtists('Fresh'), {moved.artistId});
  });

  test('the search finds the album of a last track that a stopped app had '
      'stored and not finished', () async {
    final h = app();
    final uuids = [for (var i = 0; i < TracksApi.lookupLimit + 1; i++) 't$i'];
    // They are read in the order of their ids.
    final last = ([...uuids]..sort()).last;
    final edit = await _longAlbumConflict(h, server(), uuids, {
      'album': 'Newer',
    });
    server().change(last, {'album': 'Alone'});
    final restarted = await _stopAfterFirstGroup(h, server(), edit);
    expect((await restarted.revisionsOf(edit)).keys, [last]);
    // What the stopped run writes of a track before it finishes its group.
    await restarted.container.read(trackSyncProvider.notifier).refreshTracks({
      last,
    }, rebuildParentFts: false);

    await restarted.outbox.retryTakeServerResolutions();
    expect(await restarted.entries(), isEmpty);
    expect(await restarted.foundAlbums('Alone'), {
      server().tracks[last]!.albumId,
    });
  });
}

void _manyTracksTests(_App app, _Server server) {
  group('many tracks', () {
    test("taking the server's version of 500 tracks asks for 50 of them at a "
        'time', () async {
      final h = app();
      final uuids = [for (var i = 0; i < 500; i++) 't$i'];
      final edit = await _longAlbumConflict(h, server(), uuids, {
        'title': 'Theirs',
      });

      await h.outbox.resolveTakeServer((await h.batchEntry(edit)).id);

      final http = server().http;
      expect(http.requestsMatching('POST /tracks/lookup'), hasLength(10));
      expect(http.requestsMatching('GET /tracks/t'), isEmpty);
      expect(http.lookedUp.toSet(), uuids.toSet());
      expect(await h.entries(), isEmpty);
      expect(await h.shown(uuids.last, 'title'), 'Theirs');
      expect(await h.shown(uuids.first, 'genre'), isNull);
    });

    test('a group that a busy server does not give does not keep the next one '
        "from the server's version", () async {
      final h = app();
      final uuids = [for (var i = 0; i < 51; i++) 't$i'];
      final edit = await _longAlbumConflict(h, server(), uuids, {
        'title': 'Theirs',
      });
      final read = server().http.onGetTrack;
      server().http.onGetTrack = (uuid) =>
          uuid == uuids.first ? serverBusy : read(uuid);

      await h.outbox.resolveTakeServer((await h.batchEntry(edit)).id);

      // Only the group the server was too busy for is left.
      final left = (await h.revisionsOf(edit)).keys;
      expect(left, hasLength(TracksApi.lookupLimit));
      expect(left, contains(uuids.first));
    });

    test('an answer without the stamp of the server deletes no track that it '
        'leaves out', () async {
      final h = app();
      server().http
        ..stamp = null
        ..onGetTrack = (_) => (404, {'detail': 'Track not found'});

      final isRefreshed = await h.container
          .read(trackSyncProvider.notifier)
          .refreshTracks({'q'});

      expect(isRefreshed, isFalse);
      expect(await h.shown('q', 'title'), isNotNull);
    });

    for (final (name, answer) in <(String, ServerAnswer)>[
      ('the server fails on', (500, {'detail': 'Internal Server Error'})),
      ('this app cannot read', (200, {'uuid_id': 't7'})),
    ]) {
      test('only the track $name keeps waiting for the server\'s '
          'version', () async {
        final h = app();
        final uuids = [for (var i = 0; i < 51; i++) 't$i'];
        final edit = await _longAlbumConflict(h, server(), uuids, {
          'title': 'Theirs',
        });
        final read = server().http.onGetTrack;
        server().http.onGetTrack = (uuid) => uuid == 't7' ? answer : read(uuid);

        await h.outbox.resolveTakeServer((await h.batchEntry(edit)).id);

        expect((await h.revisionsOf(edit)).keys, ['t7']);
      });
    }
  });
}

/// The person's edits of three tracks and two artists, and the artists each
/// track is to have in the end: Artist and Album artist, as indexes into
/// [names]. A fourth track of each artist is never moved. The server refuses
/// every move of the track [refused].
class _Edits {
  _Edits(this.h, this._random);

  final EditOutboxHarness h;
  final Random _random;
  final names = ['Quintet', 'Other'];
  final artistsOf = {'q': (0, 0), 'p': (0, 0), 'o': (1, 1)};
  String? refused;

  Map<String, _Tags> get expected => {
    for (final MapEntry(key: uuid, value: (artist, albumArtist))
        in artistsOf.entries)
      uuid: (names[artist], names[albumArtist]),
  };

  /// Some edits without a connection.
  Future<void> makeSome(int round) async {
    refused = _random.nextBool() ? ['q', 'p', 'o'][_random.nextInt(3)] : null;
    final home = artistsOf[refused];
    for (var step = 0; step < 8; step++) {
      final artist = _random.nextInt(2);
      if (_random.nextInt(4) == 0) {
        names[artist] = 'N$round$step';
        await h.rename(ArtistScope(artistId: [4, 5][artist]), names[artist]);
      } else {
        final uuid = artistsOf.keys.elementAt(_random.nextInt(3));
        final (first, second) = artistsOf[uuid]!;
        final (moves, movesAlbum) = [
          (true, false),
          (false, true),
          (true, true),
        ][_random.nextInt(3)];
        artistsOf[uuid] = (
          moves ? artist : first,
          movesAlbum ? artist : second,
        );
        await h.edit(uuid, {
          if (moves) 'artist': names[artist],
          if (movesAlbum) 'album_artist': names[artist],
        });
      }
    }
    if (home != null) artistsOf[refused!] = home;
  }
}

void _propertyTests(_App app, _Server server) {
  for (final seed in [2, 3, 5]) {
    test('through any mix of moves between two artists, some of them refused, '
        'and new names of both no own edit is a conflict, and each track has '
        'the names of its artists (seed $seed)', () async {
      final h = app();
      server()
        ..add(placedTrack('p', (4, 'Quintet'), (1, 'Yard')))
        ..add(placedTrack('o', (5, 'Other'), (6, 'Zero')));
      await h.sync();
      await h.outbox.sendBatches();
      final edits = _Edits(h, Random(seed));
      final patch = server().http.onPatchTrack;
      server().http.onPatchTrack = (uuid, body) =>
          uuid == edits.refused ? _locked : patch(uuid, body);
      for (var round = 0; round < 12; round++) {
        await edits.makeSome(round);
        await h.outbox.flush();
        for (final entry in await h.entries()) {
          expect(entry.status, PendingEditStatus.rejected);
          await h.outbox.dismissRejected(entry.id);
        }
        const uuids = ['q', 'p', 'o'];
        expect(server().conflicts, 0);
        expect(server().tagsOf(uuids), edits.expected);
        expect(await h.tagsOf(uuids), edits.expected);
        await h.sync();
        await h.outbox.sendBatches();
        expect(await h.tagsOf(uuids), edits.expected);
      }
    });
  }
}
