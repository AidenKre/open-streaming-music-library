// Giving an artist another name in the edit outbox: what shows at once, in a
// plain rename and in a merge with the artist who has the name, and what a
// refusal, a sync and the server's answer leave.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import '../helpers/test_sync_service.dart';

/// Beside [outboxLibrary]: singles of [theBand] from 1994, an artist with an
/// album 'morning' and with singles of no year, as [theBand] has too, and a
/// compilation with an 'Evening' of its own that has [theBand] on one track, in
/// another spelling.
const _others = [
  SeedTrack(
    uuid: 't',
    title: 'Tide',
    artistId: 7,
    artist: 'The Band',
    albumId: 10,
    albumYear: 1994,
    albumIsSingles: true,
  ),
  SeedTrack(
    uuid: 'q',
    title: 'Quiet',
    artistId: 4,
    artist: 'Quintet',
    albumId: 1,
    album: 'morning',
    albumYear: 1990,
  ),
  SeedTrack(
    uuid: 'r',
    title: 'Rare',
    artistId: 4,
    artist: 'Quintet',
    albumId: 8,
    albumIsSingles: true,
  ),
  SeedTrack(
    uuid: 'v',
    title: 'Vow',
    artistId: 5,
    artist: 'Various',
    artistTags: (artist: ' the band', albumArtist: 'Various'),
    albumId: 6,
    album: 'Evening',
    revision: 3,
  ),
];

/// A track that another device added to 'Morning' of [theBand].
const _added = SeedTrack(
  uuid: 'n',
  title: 'Night',
  artistId: 7,
  artist: 'The Band',
  albumId: 3,
  album: 'Morning',
  revision: 20,
);

/// A track of an artist this device did not know, with an 'Evening' too.
const _nonet = SeedTrack(
  uuid: 'x',
  title: 'Nine',
  artistId: 3,
  artist: 'Nonet',
  albumId: 12,
  album: 'Evening',
  revision: 21,
);

const _quintet = ArtistScope(artistId: 4);

const _seeded = {
  'artists': {4: 'Quintet', 5: 'Various', 7: 'The Band'},
  'albums': {
    1: 'morning by Quintet',
    2: 'Evening by The Band',
    3: 'Morning by The Band',
    6: 'Evening by Various',
  },
  'tracks': {
    'a': '7/3 The Band, The Band, Morning',
    'b': '7/3 The Band, The Band, Morning',
    'c': '7/2 The Band, The Band, Evening',
    's': '7/9 The Band, The Band, null',
    't': '7/10 The Band, The Band, null',
    'q': '4/1 Quintet, Quintet, morning',
    'r': '4/8 Quintet, Quintet, null',
    'v': '5/6  the band, Various, Evening',
  },
};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _shownTests();
  _refusalTests();
  _syncTests();
  _deletionTests();
  _conflictTests();
  _propertyTests();
}

Future<EditOutboxHarness> _app([List<SeedTrack> more = _others]) async {
  final h = await EditOutboxHarness.seeded(testDatabase());
  await seedLibrary(h.db, more);
  return h;
}

extension on EditOutboxHarness {
  Future<String> rename(ArtistScope artist, String newName) async =>
      (await outbox.enqueueBatch(
        target: artist,
        tracks: await outbox.tracksToRename(artist),
        edit: const MetadataEdit.empty().set(newArtistNameField, newName),
        writeMode: EditWriteMode.dbOnly,
      ))!;

  Future<Map<int, String>> artists() async => {
    for (final row in await db.watchArtists().first)
      row.read<int>('id'): row.read<String>('name'),
  };

  /// The artists and albums as their lists have them, and of each track the
  /// ids of its artist and album and its tags.
  Future<Map<String, Object?>> catalog() async => {
    'artists': await artists(),
    'albums': {
      for (final row
          in await db
              .selectAlbumList(
                ListQuery(kind: MediaKind.albums),
                orderBy: [AlbumOrderParameter(column: 'id')],
              )
              .get())
        row.read<int>('id'):
            '${row.read<String>('name')} by ${row.read<String>('artist')}',
    },
    'tracks': {
      for (final t in await db.select(db.trackmetadata).get())
        t.uuidId:
            '${t.artistId}/${t.albumId} '
            '${t.artist}, ${t.albumArtist}, ${t.album}',
    },
  };

  Future<Set<int>> foundArtists(String query) async => {
    for (final row in (await db.getSearchResults(query)).artists)
      row.read<int>('id'),
  };

  /// A library sync that brings [tracks] as the server has them, in a change
  /// stream that has got to [revision].
  Future<void> syncTracks(List<SeedTrack> tracks, {int? revision}) async =>
      syncEntries(db, await seedTestBinding(db), [
        for (final track in tracks)
          {
            'type': 'upsert',
            'revision': revision ?? track.revision,
            'uuid_id': track.uuid,
            'track': _withYear(seedTrackJson(track), track.albumYear),
          },
      ]);
}

Map<String, Object?> _withYear(Map<String, Object?> track, int? year) => {
  ...track,
  'metadata': {...track['metadata']! as Map<String, Object?>, 'year': year},
};

void _shownTests() {
  test('a plain rename shows at once in the lists and in search and keeps the '
      'ids; a refusal takes it back', () async {
    final h = await _app();
    expect(await h.outbox.tracksToRename(theBand), const [
      BatchEditTrack(uuidId: 'a', baseRevision: 1),
      BatchEditTrack(uuidId: 'b', baseRevision: 1),
      BatchEditTrack(uuidId: 'c', baseRevision: 1),
      BatchEditTrack(uuidId: 's', baseRevision: 1),
      BatchEditTrack(uuidId: 't', baseRevision: 1),
      BatchEditTrack(uuidId: 'v', baseRevision: 3),
    ]);

    final id = await h.rename(theBand, '  Octet ');

    expect(await h.catalog(), {
      'artists': {4: 'Quintet', 5: 'Various', 7: 'Octet'},
      'albums': {
        1: 'morning by Quintet',
        2: 'Evening by Octet',
        3: 'Morning by Octet',
        6: 'Evening by Various',
      },
      'tracks': {
        ..._seeded['tracks']!,
        'a': '7/3 Octet, Octet, Morning',
        'b': '7/3 Octet, Octet, Morning',
        'c': '7/2 Octet, Octet, Evening',
        's': '7/9 Octet, Octet, null',
        't': '7/10 Octet, Octet, null',
        'v': '5/6 Octet, Various, Evening',
      },
    });
    expect(await h.foundArtists('Octet'), {7});
    expect(await h.foundAlbums('Octet'), {2, 3, 9, 10});
    expect(await h.foundTracks('Octet'), {'a', 'b', 'c', 's', 't', 'v'});
    expect(await h.foundArtists('Band'), isEmpty);

    await h.takeBack(id);
    expect(await h.catalog(), _seeded);
    expect(await h.foundArtists('Band'), {7});
    expect(await h.foundAlbums('Octet'), isEmpty);
  });

  test('a merge moves everything to the artist who has the name, at once in '
      'the lists and in search; a refusal takes it back and keeps a later '
      'edit of a track', () async {
    final h = await _app();

    final id = await h.rename(theBand, 'quintet');

    expect(await h.catalog(), {
      'artists': {4: 'Quintet', 5: 'Various'},
      'albums': {
        1: 'morning by Quintet',
        2: 'Evening by Quintet',
        3: 'Morning (The Band) by Quintet',
        6: 'Evening by Various',
      },
      'tracks': {
        ..._seeded['tracks']!,
        'a': '4/3 Quintet, Quintet, Morning (The Band)',
        'b': '4/3 Quintet, Quintet, Morning (The Band)',
        'c': '4/2 Quintet, Quintet, Evening',
        's': '4/8 Quintet, Quintet, null', // the singles of one year are one
        't': '4/10 Quintet, Quintet, null',
        'v': '5/6 Quintet, Various, Evening',
      },
    });
    expect(await h.foundArtists('Band'), isEmpty);
    expect(await h.foundAlbums('Band'), {3});
    expect(await h.foundAlbums('Quintet'), {1, 2, 3, 8, 10});
    expect(await h.foundTracks('Band'), {'a', 'b'});

    await h.editTrack('a', {'artist': 'Solo', 'album': 'Elsewhere'});
    await h.takeBack(id);
    expect(await h.catalog(), {
      ..._seeded,
      'tracks': {..._seeded['tracks']!, 'a': '7/3 Solo, The Band, Elsewhere'},
    });
    expect(await h.foundArtists('Band'), {7});
    expect(await h.foundAlbums('Quintet'), {1, 8});
  });

  test("a name that differs from the artist's own only in case is a plain "
      'rename, and a blank one is not queued', () async {
    final h = await _app();
    await h.rename(theBand, 'THE band');
    expect((await h.artists())[7], 'THE band');
    expect(await h.shown('v', 'artist'), 'THE band');
    expect(
      (await h.catalog())['albums'],
      containsPair(3, 'Morning by THE band'),
    );

    final blank = await h.outbox.enqueueBatch(
      target: theBand,
      tracks: await h.outbox.tracksToRename(theBand),
      edit: const MetadataEdit.empty().set(newArtistNameField, ' '),
      writeMode: EditWriteMode.dbAndMaster,
    );
    expect(blank, isNull);
    expect(await h.entries(), hasLength(1));
  });
}

void _refusalTests() {
  test('a merge whose new album name is taken is sent as a rename; the '
      "refusal puts everything back and gives the server's sentence", () async {
    const taken = SeedTrack(
      uuid: 'z',
      title: 'Zeal',
      artistId: 4,
      artist: 'Quintet',
      albumId: 11,
      album: 'MORNING (the band)',
    );
    const sentence = 'The album name "Morning (The Band)" is already in use.';
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    await seedLibrary(h.db, [..._others, taken]);
    final before = await h.catalog();
    final id = await h.rename(theBand, 'Quintet');
    expect(await h.shown('c', 'artist'), 'Quintet');

    server.answerOnce(
      refusal(409, 'album_name_in_use', sentence, retryable: false),
    );
    await h.outbox.flush();

    expect(server.batches.single, {
      'batch_id': id,
      'artist_id': 7,
      'new_artist_name': 'Quintet',
      'write_mode': 'db_only',
      'tracks': [
        for (final uuid in ['a', 'b', 'c', 's', 't'])
          {'uuid_id': uuid, 'base_revision': 1},
        {'uuid_id': 'v', 'base_revision': 3},
      ],
    });
    final entry = await h.batchEntry(id);
    expect((entry.status, entry.rejectionReason), ('rejected', sentence));
    expect(await h.catalog(), before);
  });

  test('a merge is not shown when the artist has the new album name '
      'already', () async {
    final h = await _app([
      ..._others,
      const SeedTrack(
        uuid: 'z',
        title: 'Zeal',
        artistId: 7,
        artist: 'The Band',
        albumId: 11,
        album: 'MORNING (the band)',
      ),
    ]);
    final before = await h.catalog();
    final id = await h.rename(theBand, 'Quintet');
    final waiting = await h.catalog();
    expect(waiting['artists'], before['artists']);
    expect(waiting['albums'], before['albums']);
    expect(await h.shown('c', 'artist'), 'Quintet');

    await h.takeBack(id);
    expect(await h.catalog(), before);
  });

  for (final (what, edit) in [
    ('rename', (EditOutboxHarness h) => h.rename(theBand, 'Octet')),
    (
      'album edit',
      (EditOutboxHarness h) =>
          h.editAll(firstAlbum, ['a', 'b'], {'album': 'Noon'}),
    ),
  ]) {
    test('a rename is sent after an earlier $what that the server keeps '
        'waiting, and meets the old names once that one is refused', () async {
      final server = EditServer()..answerOnce(diskFull);
      final h = await EditOutboxHarness.onServer(testDatabase(), server);
      await seedLibrary(h.db, _others);
      final first = await edit(h);
      final second = await h.rename(_quintet, 'The Band');

      await h.outbox.flush();
      expect([for (final sent in server.batches) sent['batch_id']], [first]);

      await h.takeBack(first);
      expect(await h.artists(), {5: 'Various', 7: 'The Band'});
      expect(
        (await h.catalog())['albums'],
        containsPair(1, 'morning (Quintet) by The Band'),
      );
      expect(await h.foundArtists('Octet'), isEmpty);
      await h.outbox.flush();
      expect(server.batches.last['batch_id'], second);
    });
  }
}

void _syncTests() {
  test('a sync of the renamed artist keeps the merge on it, and a refusal then '
      'goes back to what the server has', () async {
    final h = await _app();
    final id = await h.rename(theBand, 'Quintet');
    await h.syncTracks([outboxLibrary.first, _added]);
    expect(await h.artists(), {4: 'Quintet', 5: 'Various'});
    expect(await h.shown('b', 'album'), 'Morning (The Band)');

    await h.takeBack(id);
    expect(await h.catalog(), {
      ..._seeded,
      'tracks': {..._seeded['tracks']!, 'n': '7/3 The Band, The Band, Morning'},
    });
  });

  test('a rename that waits becomes a merge when a sync brings an artist of '
      'that name', () async {
    final h = await _app();
    final id = await h.rename(theBand, 'Nonet');
    await h.syncTracks([_nonet]);
    expect(await h.artists(), {3: 'Nonet', 4: 'Quintet', 5: 'Various'});
    expect(
      (await h.catalog())['albums'],
      containsPair(2, 'Evening (The Band) by Nonet'),
    );

    await h.takeBack(id);
    expect(await h.artists(), {..._seeded['artists']!, 3: 'Nonet'});
    expect((await h.catalog())['albums'], {
      ..._seeded['albums']!,
      12: 'Evening by Nonet',
    });
  });

  test('a rename that the server saved as a merge, with an artist this device '
      'did not know, ends as the server has it after the syncs', () async {
    final h = await _app();
    final id = await h.rename(theBand, 'Nonet');
    const uuids = ['a', 'b', 'c', 's', 't', 'v'];
    await h.db.settleSavedBatch((await h.batchEntry(id)).id, {
      for (final (i, uuid) in uuids.indexed) uuid: 30 + i,
    });
    expect((await h.artists())[7], 'Nonet');

    await h.syncTracks([_nonet]);
    await h.syncTracks([
      for (final (uuid, albumId, album, year) in [
        ('a', 3, 'Morning', 1970),
        ('b', 3, 'Morning', 1970),
        ('c', 2, 'Evening (The Band)', 1980),
        ('s', 9, null, null),
        ('t', 10, null, 1994),
      ])
        SeedTrack(
          uuid: uuid,
          title: uuid,
          artistId: 3,
          artist: 'Nonet',
          albumId: albumId,
          album: album,
          albumYear: year,
          revision: 40,
        ),
    ]);
    expect(await h.artists(), {3: 'Nonet', 4: 'Quintet', 5: 'Various'});
    expect((await h.catalog())['albums'], {
      ..._seeded['albums']!,
      2: 'Evening (The Band) by Nonet',
      3: 'Morning by Nonet',
      12: 'Evening by Nonet',
    });
  });
}

void _deletionTests() {
  test('a merge whose tracks were all deleted on the server leaves nothing of '
      'the old artist', () async {
    final h = await _app();
    final id = await h.rename(theBand, 'Quintet');
    await syncEntries(h.db, await seedTestBinding(h.db), [
      for (final (i, uuid) in ['a', 'b', 'c', 's', 't', 'v'].indexed)
        {'type': 'delete', 'revision': 20 + i, 'uuid_id': uuid, 'track': null},
    ]);
    expect((await h.batchEntry(id)).status, 'rejected');
    expect(await h.catalog(), {
      'artists': {4: 'Quintet'},
      'albums': {1: 'morning by Quintet'},
      'tracks': {
        'q': '4/1 Quintet, Quintet, morning',
        'r': '4/8 Quintet, Quintet, null',
      },
    });
    expect(await h.foundArtists('Band'), isEmpty);
  });

  for (final name in ['Octet', 'Quintet']) {
    test('an artist whose tracks were deleted on the server does not come back '
        'when the new name "$name" is refused', () async {
      final h = await _app();
      final id = await h.rename(theBand, name);
      await syncEntries(h.db, await seedTestBinding(h.db), [
        for (final (i, uuid) in ['a', 'b', 'c', 's', 't'].indexed)
          {
            'type': 'delete',
            'revision': 20 + i,
            'uuid_id': uuid,
            'track': null,
          },
      ]);

      await h.takeBack(id);
      expect(await h.catalog(), {
        'artists': {4: 'Quintet', 5: 'Various'},
        'albums': {1: 'morning by Quintet', 6: 'Evening by Various'},
        'tracks': {
          'q': '4/1 Quintet, Quintet, morning',
          'r': '4/8 Quintet, Quintet, null',
          'v': '5/6  the band, Various, Evening',
        },
      });
    });
  }
}

void _conflictTests() {
  group('a merge in conflict over a track that came in meanwhile', () {
    late EditOutboxHarness h;
    late PendingEdit entry;
    setUp(() async {
      h = await _app();
      final id = await h.rename(theBand, 'Quintet');
      entry = await h.batchEntry(id);
      await h.db.setBatchInConflict(entry.id, {'n': 20});
      await h.syncTracks([_added]);
    });

    test('shows on that track too with Keep mine, and a refusal takes it '
        'back there', () async {
      await h.outbox.resolveKeepMine(entry.id);
      expect(
        ((await h.catalog())['tracks']! as Map)['n'],
        '4/3 Quintet, Quintet, Morning (The Band)',
      );
      expect(await h.foundTracks('Night Quintet'), {'n'});
      await h.takeBack(entry.batchId!);
      expect(
        ((await h.catalog())['tracks']! as Map)['n'],
        '7/3 The Band, The Band, Morning',
      );
    });

    test('is gone from the lists at once with Take server', () async {
      await h.outbox.resolveTakeServer(entry.id);
      expect(await h.artists(), _seeded['artists']);
      expect((await h.catalog())['albums'], _seeded['albums']);
    });
  });
}

/// Renames, merges and edits of albums and tracks over each other, with syncs
/// in between.
void _propertyTests() {
  const names = ['The Band', 'quintet', 'Quintet', 'Octet', 'VARIOUS'];
  const albumNames = ['Morning', 'evening', 'Morning (The Band)', 'Noon'];
  final server = [...outboxLibrary, ..._others];

  for (var seed = 0; seed < 12; seed++) {
    test('edits taken back in any order leave the library as it was, and it is '
        'whole after each step (run $seed)', () async {
      final random = Random(seed);
      T pick<T>(Iterable<T> from) =>
          from.elementAt(random.nextInt(from.length));
      final h = await _app();
      final waiting = <String>[];

      Future<void> expectWhole(String after) async {
        final artists = await h.artists();
        final albums = {
          for (final row in await h.db.select(h.db.albums).get()) row.id: row,
        };
        final tracks = await h.db.select(h.db.trackmetadata).get();
        for (final t in tracks) {
          expect(albums[t.albumId]?.artistId, t.artistId, reason: after);
        }
        expect(artists.keys.toSet(), {
          for (final t in tracks) t.artistId,
        }, reason: after);
        for (final MapEntry(key: id, value: name) in artists.entries) {
          expect(await h.foundArtists(name), contains(id), reason: after);
        }
      }

      for (var step = 0; step < 30; step++) {
        switch (random.nextInt(7)) {
          case 0 || 1 || 2:
            final artist = ArtistScope(
              artistId: pick((await h.artists()).keys),
            );
            // A rename before this one can wait with new tags on the tracks
            // and the old rows, while it wants a name that is taken.
            if ((await h.outbox.tracksToRename(artist)).isEmpty) continue;
            waiting.add(await h.rename(artist, pick(names)));
          case 3:
            final album = pick(
              (await h.db.select(h.db.albums).get()).where(
                (album) => !album.isSingleGrouping,
              ),
            );
            final tracks = await (h.db.select(
              h.db.trackmetadata,
            )..where((t) => t.albumId.equals(album.id))).get();
            waiting.add(
              await h.editAll(
                AlbumScope(artistId: album.artistId, albumId: album.id),
                [for (final t in tracks) t.uuidId],
                {'album': pick(albumNames)},
              ),
            );
          case 4 || 5 when waiting.isNotEmpty:
            await h.takeBack(waiting.removeAt(random.nextInt(waiting.length)));
          case _:
            await h.syncTracks([pick(server)], revision: 100 + step);
        }
        await expectWhole('step $step');
      }
      while (waiting.isNotEmpty) {
        await h.takeBack(waiting.removeAt(random.nextInt(waiting.length)));
      }
      expect(await h.catalog(), _seeded);
    });
  }
}
