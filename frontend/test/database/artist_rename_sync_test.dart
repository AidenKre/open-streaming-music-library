// The merge of two artists that the server saved, when a sync brings its
// tracks before the answer to the edit is recorded.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/library_seed.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import '../helpers/test_sync_service.dart';

const _quintet = (4, 'Quintet');

/// Beside [outboxLibrary]: a second single of [theBand], in the same row, and
/// an album of another artist that has the name of [firstAlbum].
final _others = [
  placedTrack('u', (7, 'The Band'), (9, null)),
  placedTrack('q', _quintet, (1, 'morning'), 1990),
];

/// [_others] and [outboxLibrary] on the server once the merge is saved.
/// Another device gave Quintet's album a new name before that, so the server
/// had no reason to rename [firstAlbum].
final _onServer = {
  'q': placedTrack('q', _quintet, (1, 'Dawn'), 1990),
  'a': placedTrack('a', _quintet, (3, 'Morning'), 1970),
  'b': placedTrack('b', _quintet, (3, 'Morning'), 1970),
  'c': placedTrack('c', _quintet, (2, 'Evening'), 1980),
  's': placedTrack('s', _quintet, (9, null)),
  'u': placedTrack('u', _quintet, (9, null)),
};

const _catalogOnServer = {
  'artists': {4: 'Quintet'},
  'albums': {
    1: 'Dawn by Quintet',
    2: 'Evening by Quintet',
    3: 'Morning by Quintet',
  },
  'tracks': {
    'q': '4/1 Quintet, Quintet, Dawn',
    'a': '4/3 Quintet, Quintet, Morning',
    'b': '4/3 Quintet, Quintet, Morning',
    'c': '4/2 Quintet, Quintet, Evening',
    's': '4/9 Quintet, Quintet, null',
    'u': '4/9 Quintet, Quintet, null',
  },
};

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _albumNameTests();
  _partlySyncedBatchTests();
  _partlySyncedRenameTests();
  _singlesTests();
  _orderTests();
}

/// A device on which the merge of [theBand] into Quintet waits for its answer.
class _MergingDevice {
  _MergingDevice(this.h, this._entryId, this._saved);

  /// The server saved the merged tracks in the order of [saved].
  static Future<_MergingDevice> start({
    AppDatabase? db,
    List<String> saved = const ['a', 'b', 'c', 's', 'u'],
  }) async {
    final h = await EditOutboxHarness.seeded(db ?? testDatabase());
    await seedLibrary(h.db, _others);
    final entry = await h.batchEntry(await h.rename(theBand, 'Quintet'));
    await h.db.keepBatchSent(entry.id);
    return _MergingDevice(h, entry.id, {
      for (final (i, uuid) in saved.indexed) uuid: 30 + i,
    });
  }

  final EditOutboxHarness h;
  final int _entryId;

  /// The revision the merge gave each of its tracks.
  final Map<String, int> _saved;

  /// A page of a sync with [uuids] as the server has them now.
  Future<void> syncPage(List<String> uuids) async =>
      syncEntries(h.db, await seedTestBinding(h.db), [
        for (final uuid in uuids)
          // Quintet's album got its name before the merge.
          _entry(_onServer[uuid]!, _saved[uuid] ?? 20),
      ]);

  static Map<String, Object?> _entry(SeedTrack track, int revision) {
    final entry = seedTrackEntry(track, revision: revision);
    (entry['track']! as Map<String, Object?>)['revision'] = revision;
    return entry;
  }

  Future<void> recordAnswer() => h.db.settleSavedBatch(_entryId, _saved);

  Future<Map<int, Album>> albumRows() async => {
    for (final row in await h.db.select(h.db.albums).get()) row.id: row,
  };
}

void _albumNameTests() {
  test('tracks that a sync brought at the saved revision keep the album name '
      'of the server once the answer is recorded', () async {
    final device = await _MergingDevice.start();
    final h = device.h;
    expect(await h.shown('a', 'album'), 'Morning (The Band)');

    await device.syncPage(['q', 'a', 'b', 'c', 's', 'u']);
    await device.recordAnswer();

    expect(await h.catalog(), _catalogOnServer);
    expect(await h.foundTracks('Band'), isEmpty);
    expect(await h.foundTracks('Morning'), {'a', 'b'});
    expect(await h.entries(), isEmpty);
  });

  test('an answer between two pages of the sync takes the guessed name back '
      'on the tracks of the first page only', () async {
    final device = await _MergingDevice.start();
    final h = device.h;
    await device.syncPage(['q', 'a']);
    await device.recordAnswer();
    expect(await h.shown('a', 'album'), 'Morning');
    expect(await h.shown('b', 'album'), 'Morning (The Band)');
    expect(await h.artists(), {4: 'Quintet'});
    expect((await h.catalog())['albums'], _catalogOnServer['albums']);

    await device.syncPage(['b', 'c', 's', 'u']);
    expect(await h.catalog(), _catalogOnServer);
  });

  for (final isAnswerFirst in [true, false]) {
    test(
      'an album stays with the artist the server gave it when its other '
      'track is deleted ${isAnswerFirst ? 'after' : 'before'} the answer',
      () async {
        final device = await _MergingDevice.start();
        final h = device.h;
        await device.syncPage(['q', 'a']);
        await device.syncPage(['c']);
        if (isAnswerFirst) await device.recordAnswer();
        await syncEntries(h.db, await seedTestBinding(h.db), [
          for (final (i, uuid) in ['b', 's', 'u'].indexed)
            {
              'type': 'delete',
              'revision': 40 + i,
              'uuid_id': uuid,
              'track': null,
            },
        ]);
        if (!isAnswerFirst) await device.recordAnswer();
        expect(await h.catalog(), {
          'artists': {4: 'Quintet'},
          'albums': _catalogOnServer['albums'],
          'tracks': {
            'q': '4/1 Quintet, Quintet, Dawn',
            'a': '4/3 Quintet, Quintet, Morning',
            'c': '4/2 Quintet, Quintet, Evening',
          },
        });
      },
    );
  }

  test('an album stays with the artist the server gave it when a sync brings '
      'an album that takes the guessed name', () async {
    final device = await _MergingDevice.start();
    await device.syncPage(['a']);
    await syncEntries(device.h.db, await seedTestBinding(device.h.db), [
      seedTrackEntry(
        placedTrack('x', _quintet, (5, 'Morning (The Band)')),
        revision: 40,
      ),
    ]);
    expect(await device.h.shown('b', 'album'), 'Morning (The Band)');
    expect((await device.albumRows())[3]?.artistId, 4);
  });
}

void _partlySyncedBatchTests() {
  test('the tracks of a batch edit that a sync has not brought yet keep the '
      'edit once the answer is recorded', () async {
    final h = await EditOutboxHarness.seeded(testDatabase());
    final batch = await h.batchEntry(
      await h.editAll(firstAlbum, ['a', 'b'], {'genre': 'Folk'}),
    );
    await h.db.keepBatchSent(batch.id);
    // Someone has cleared the genre on the server meanwhile.
    final onServer = placedTrack('a', (7, 'The Band'), (3, 'Morning'), 1970);
    await syncEntries(h.db, await seedTestBinding(h.db), [
      _MergingDevice._entry(onServer, 32),
    ]);

    await h.db.settleSavedBatch(batch.id, {'a': 30, 'b': 31});
    expect(await h.shown('a', 'genre'), isNull);
    expect(await h.shown('b', 'genre'), 'Folk');
  });
}

void _partlySyncedRenameTests() {
  /// A rename of [theBand] to a name no one has, which the server saved, after
  /// a sync that brought only [synced].
  Future<EditOutboxHarness> renamedAfter(SeedTrack synced) async {
    final h = await EditOutboxHarness.seeded(testDatabase());
    await seedLibrary(h.db, [_onCompilation('The Band')]);
    final entry = await h.batchEntry(await h.rename(theBand, 'Combo'));
    await h.db.keepBatchSent(entry.id);
    final saved = {
      for (final (i, uuid) in ['a', 'b', 'c', 's', 'v'].indexed) uuid: 30 + i,
    };
    await syncEntries(h.db, await seedTestBinding(h.db), [
      _MergingDevice._entry(synced, saved[synced.uuid]!),
    ]);
    await h.db.settleSavedBatch(entry.id, saved);
    expect(await h.entries(), isEmpty);
    return h;
  }

  test('an artist keeps the new name when the answer is recorded after a sync '
      'of one track on a compilation, and has the name of the server after a '
      'sync of one of their own', () async {
    final h = await renamedAfter(_onCompilation('Combo'));
    expect(await h.artists(), containsPair(7, 'Combo'));
    expect(await h.foundArtists('Combo'), {7});
    expect(await h.foundArtists('Band'), isEmpty);
    expect(await h.shown('v', 'artist'), 'Combo');
    expect(await h.shown('a', 'artist'), 'Combo');

    final own = placedTrack('a', (7, 'Trio'), (3, 'Morning'), 1970);
    final other = await renamedAfter(own);
    expect(await other.artists(), containsPair(7, 'Trio'));
    expect(await other.shown('a', 'artist'), 'Trio');
  });
}

/// A track with [artist] as its Artist that is listed under another one.
SeedTrack _onCompilation(String artist) => SeedTrack(
  uuid: 'v',
  title: 'Various one',
  artistId: 5,
  artist: 'Various',
  artistTags: (artist: artist, albumArtist: 'Various'),
  albumId: 12,
  album: 'Hits',
);

void _singlesTests() {
  test('the singles of a year keep their album row when a sync has brought '
      'only the first of them', () async {
    final device = await _MergingDevice.start();
    await device.syncPage(['s']);

    final row = (await device.albumRows())[9];
    expect((row?.artistId, row?.isSingleGrouping), (4, true));
    final tracks = (await device.h.catalog())['tracks']! as Map;
    expect(tracks['s'], '4/9 Quintet, Quintet, null');
    expect(tracks['u'], '4/9 Quintet, Quintet, null');
    expect(await device.h.foundAlbums('Quintet'), contains(9));
  });
}

void _orderTests() {
  /// Every track has its album row, under the artist of the merge, and once the
  /// answer is recorded those of [synced] show what the server has.
  Future<void> expectWhole(
    _MergingDevice device,
    Set<String> synced, {
    required bool answered,
    required String reason,
  }) async {
    final albums = await device.albumRows();
    final db = device.h.db;
    for (final track in await db.select(db.trackmetadata).get()) {
      final uuid = track.uuidId;
      expect(albums[track.albumId]?.artistId, 4, reason: '$uuid, $reason');
      if (!answered || !synced.contains(uuid)) continue;
      expect(track.album, _onServer[uuid]!.album, reason: '$uuid, $reason');
    }
  }

  /// Syncs one track after another, with the answer after [pagesBefore] of
  /// them, on a device of its own.
  Future<void> syncAround(int pagesBefore, List<String> merged) async {
    final db = testDatabase();
    final device = await _MergingDevice.start(db: db, saved: merged);
    final synced = <String>{};
    final steps = <String?>['q', ...merged]..insert(pagesBefore, null);
    for (final (i, uuid) in steps.indexed) {
      if (uuid == null) {
        await device.recordAnswer();
      } else {
        await device.syncPage([uuid]);
        synced.add(uuid);
      }
      await expectWhole(
        device,
        synced,
        answered: i >= pagesBefore,
        reason: 'step $i of $steps',
      );
    }
    expect(await device.h.catalog(), _catalogOnServer, reason: '$steps');
    await db.close();
  }

  test('the library ends as the server has it wherever the answer comes among '
      'the pages of the sync, and is whole after each step', () async {
    for (var seed = 0; seed < 3; seed++) {
      final merged = ['a', 'b', 'c', 's', 'u']..shuffle(Random(seed));
      for (var pagesBefore = 0; pagesBefore <= 6; pagesBefore++) {
        await syncAround(pagesBefore, merged);
      }
    }
  });
}
