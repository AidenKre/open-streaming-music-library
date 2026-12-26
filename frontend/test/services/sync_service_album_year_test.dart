// The year of a named album on this device: the highest among its tracks as
// the server has them, and on top of it the year of an edit that waits.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/library_seed.dart';
import '../helpers/server_binding.dart';
import '../helpers/sync_tombstone.dart';
import '../helpers/test_database.dart';
import '../helpers/test_sync_service.dart';

void main() {
  _orderTests();
  _leavingTests();
  _waitingAlbumEditTests();
  _waitingTrackEditTests();
  _givenUpEditTests();
  _randomTests();
}

const _live = AlbumScope(artistId: 7, albumId: 3);

/// A track of the artist's album [album] of [year].
SeedTrack _track(String uuid, int? year, {int album = 3}) =>
    placedTrack(uuid, (7, 'The Band'), (album, 'Album $album'), year);

final _old = _track('old', 1999);
final _new = _track('new', 2019);

/// A device that has synced [tracks], in that order.
Future<EditOutboxHarness> _synced(List<SeedTrack> tracks) async {
  final h = EditOutboxHarness(testDatabase());
  await h.syncTracks(tracks);
  return h;
}

Future<Map<int, int?>> _years(EditOutboxHarness h) async => {
  for (final MapEntry(key: id, value: row) in (await h.albumRows()).entries)
    id: row.$2,
};

void _orderTests() {
  test('an album has the highest year of its tracks, whatever order they '
      'arrive in, in one page or two', () async {
    for (final tracks in [
      [_old, _new, _track('unknown', null)],
      [_track('unknown', null), _new, _old],
    ]) {
      final order = [for (final track in tracks) track.uuid];
      final h = await _synced(tracks);
      expect(await _years(h), {3: 2019}, reason: 'one page, $order');

      final db = testDatabase();
      await syncPages(db, await seedTestBinding(db), [
        for (final (i, track) in tracks.indexed)
          [seedTrackEntry(track, revision: i + 1)],
      ]);
      expect(await _years(EditOutboxHarness(db)), {
        3: 2019,
      }, reason: 'a page each, $order');
    }
  });
}

void _leavingTests() {
  test('an album gets the highest year of the tracks it has left when one is '
      'deleted, and none when that is unknown', () async {
    final h = await _synced([_track('unknown', null), _old, _new]);
    await applySyncTombstone(h.db, ['new']);
    expect(await _years(h), {3: 1999});
    await applySyncTombstone(h.db, ['old']);
    expect(await _years(h), {3: null});
  });

  test('a track that moves to another album takes its year along', () async {
    final h = await _synced([_old, _new, _track('other', 2001, album: 4)]);
    await h.syncTracks([_track('new', 2019, album: 4)], revision: 2);
    expect(await _years(h), {3: 1999, 4: 2019});
  });
}

void _waitingAlbumEditTests() {
  test('the year of a waiting edit of the album stays on top of a sync, and '
      'the highest year is back without it', () async {
    final h = await _synced([_old, _new]);
    final id = await h.editAll(_live, ['old', 'new'], {'year': 2005});
    await h.syncTracks([_old], revision: 1);
    expect(await _years(h), {3: 2005});
    await h.takeBack(id);
    expect(await _years(h), {3: 2019});
  });

  test('a track deleted under a waiting edit of the album no longer counts '
      'once that is discarded', () async {
    final h = await _synced([_old, _new]);
    final id = await h.editAll(_live, ['old', 'new'], {'date': '2005-06-01'});
    await applySyncTombstone(h.db, ['new']);
    expect(await _years(h), {3: 2005});
    await h.takeBack(id);
    expect(await _years(h), {3: 1999});
  });
}

void _waitingTrackEditTests() {
  test('a year that waits in the edit of a track does not count for its '
      'album', () async {
    final h = await _synced([_old, _new]);
    await h.editTrack('new', {'year': 2030});
    await h.syncTracks([_old], revision: 1);
    expect(await h.shown('new', 'year'), 2030);
    expect(await _years(h), {3: 2019});
  });

  test('a year the server has by now counts also while an edit with the same '
      'year waits', () async {
    final h = await _synced([_track('old', 2001), _new]);
    await h.editTrack('new', {'year': 2005});
    await h.syncTracks([_track('new', 2005)], revision: 2);
    expect(await _years(h), {3: 2005});
    await h.syncTracks([_old], revision: 3);
    expect(await _years(h), {3: 2005});
  });
}

void _givenUpEditTests() {
  test('a synced year of a track counts although an edit with the same year '
      'was refused before', () async {
    final h = await _synced([_old, _new]);
    await h.editTrack('new', {'year': 2005});
    await h.db.rejectEdit((await h.entries()).single.id, 'Refused.');
    await h.syncTracks([_track('new', 2005)], revision: 2);
    await h.syncTracks([_old], revision: 3);
    expect(await _years(h), {3: 2005});
  });

  test('a synced year of a track counts although the edit the person gave up '
      'for it is not finished', () async {
    final h = await _synced([_old, _new]);
    await h.editTrack('new', {'year': 2005});
    final id = (await h.entries()).single.id;
    await h.db.setTrackEditInConflict(id, 2);
    await h.db.markTakeServer(id);
    await h.syncTracks([_track('new', 2012)], revision: 2);
    await h.syncTracks([_old], revision: 3);
    expect(await _years(h), {3: 2012});
  });
}

/// A server with three albums, whose tracks come, go, move and change their
/// year, and a device with edits that wait.
class _Run {
  _Run(int seed, this.h) : _random = Random(seed);

  final Random _random;
  final EditOutboxHarness h;
  final _server = <String, (int album, int? year)>{};

  /// The waiting edits of albums, and the year each shows.
  final _albumEdits = <int, (String batchId, int year)>{};
  int _revision = 1;

  int? _anyYear() => _random.nextInt(6) == 0 ? null : 1990 + _random.nextInt(9);

  Future<void> syncSome() async {
    final entries = <Map<String, Object?>>[];
    for (var i = 0; i <= _random.nextInt(3); i++) {
      final uuid = 't${_random.nextInt(7)}';
      _revision++;
      if (_server.containsKey(uuid) && _random.nextInt(3) == 0) {
        _server.remove(uuid);
        entries.add({
          ...{'type': 'delete', 'revision': _revision},
          ...{'uuid_id': uuid, 'track': null},
        });
      } else {
        final (album, year) = (3 + _random.nextInt(3), _anyYear());
        _server[uuid] = (album, year);
        entries.add(
          seedTrackEntry(_track(uuid, year, album: album), revision: _revision),
        );
      }
    }
    await syncEntries(h.db, await seedTestBinding(h.db), entries);
  }

  Future<void> editSome() async {
    if (_server.isEmpty) return;
    final uuid = _server.keys.elementAt(_random.nextInt(_server.length));
    final year = 2000 + _random.nextInt(9);
    if (_random.nextBool()) {
      await h.editTrack(uuid, {'year': year});
      return;
    }
    final album = _server[uuid]!.$1;
    if (_albumEdits.containsKey(album)) return;
    final tracks = [
      for (final MapEntry(key: uuid, :value) in _server.entries)
        if (value.$1 == album) uuid,
    ];
    final scope = AlbumScope(artistId: 7, albumId: album);
    final id = await h.editAll(scope, tracks, {'year': year});
    _albumEdits[album] = (id, year);
  }

  Future<void> discardSome() async {
    if (_albumEdits.isEmpty) return;
    final album = _albumEdits.keys.first;
    await h.takeBack(_albumEdits.remove(album)!.$1);
  }

  /// An edit whose last track was deleted is over, and shows no more.
  Future<void> forgetRefused() async {
    final open = {
      for (final entry in await h.entries())
        if (entry.status == PendingEditStatus.pending) entry.batchId,
    };
    _albumEdits.removeWhere((_, edit) => !open.contains(edit.$1));
  }

  Map<int, int?> expected() {
    final years = <int, int?>{};
    for (final (album, year) in _server.values) {
      final highest = years[album];
      years[album] = highest == null || (year != null && year > highest)
          ? year
          : highest;
    }
    return {
      for (final MapEntry(key: album, value: year) in years.entries)
        album: _albumEdits[album]?.$2 ?? year,
    };
  }
}

void _randomTests() {
  test('after any row of syncs, edits and discards each album has the highest '
      'year the server has for it, or that of its waiting edit', () async {
    for (var seed = 0; seed < 6; seed++) {
      final run = _Run(seed, EditOutboxHarness(testDatabase()));
      for (var step = 0; step < 25; step++) {
        await run.syncSome();
        await run.forgetRefused();
        expect(await _years(run.h), run.expected(), reason: '$seed, $step');
        await run.editSome();
        if (step % 3 == 2) await run.discardSome();
        expect(await _years(run.h), run.expected(), reason: '$seed, $step b');
      }
    }
  });
}
