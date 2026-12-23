// An album's own row and search entry while an edit of the whole album waits
// in the edit outbox.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/server_binding.dart';
import '../helpers/stamped_server.dart';
import '../helpers/test_database.dart';
import '../helpers/test_sync_service.dart';

const _asSynced = {3: ('Morning', 1970), 2: ('Evening', 1980)};

void main() {
  _renameTests();
  _rowStaysTests();
  _sharedNameTests();
  _syncTests();
}

void _renameTests() {
  test('a renamed album has its new name and year at once in the list, in its '
      'row and in search, and its old ones once it is taken back', () async {
    final h = await EditOutboxHarness.seeded(testDatabase());
    Future<List<Object?>> listed() async => [
      for (final row in await h.db.getAlbums(artistId: 7))
        if (row.read<int>('id') == 3) row.readNullable<String>('name'),
    ];

    final id = await h.editAll(
      firstAlbum,
      ['a', 'b'],
      {'album': 'Sunrise', 'year': 1971},
    );
    expect(await listed(), ['Sunrise']);
    expect(await h.albumRows(), {..._asSynced, 3: ('Sunrise', 1971)});
    expect(await h.foundAlbums('Sunrise'), {3});
    expect(await h.foundAlbums('Morning'), isEmpty);
    expect(await h.foundTracks('Sunrise'), {'a', 'b'});

    // An edit of one track changes no album, whatever it is given.
    await h.editTrack('a', {'album': 'Elsewhere', 'year': 1950});
    expect(await h.albumRows(), {..._asSynced, 3: ('Sunrise', 1971)});
    expect(await h.foundAlbums('Elsewhere'), isEmpty);

    await h.outbox.takeBackBatch(id);
    expect(await listed(), ['Morning']);
    expect(await h.albumRows(), _asSynced);
    expect(await h.foundAlbums('Morning'), {3});
    expect(await h.foundAlbums('Sunrise'), isEmpty);
    expect(await h.shown('a', 'album'), 'Elsewhere');
    expect(await h.shown('b', 'album'), 'Morning');
  });

  test(
    'a new year alone keeps the name, and a cleared one is unknown',
    () async {
      final h = await EditOutboxHarness.seeded(testDatabase());
      await h.editAll(firstAlbum, ['a', 'b'], {'year': null});
      await h.editAll(otherAlbum, ['c'], {'genre': 'Jazz'});
      expect(await h.albumRows(), {..._asSynced, 3: ('Morning', null)});
    },
  );

  test('naming the album artist the album already has is no change of '
      'artist', () async {
    final h = await EditOutboxHarness.seeded(testDatabase());
    await h.editAll(
      firstAlbum,
      ['a', 'b'],
      {'album': 'Sunrise', 'album_artist': 'The Band'},
    );
    expect(await h.albumRows(), {..._asSynced, 3: ('Sunrise', 1970)});
  });
}

void _rowStaysTests() {
  for (final (why, target, tracks, values) in [
    (
      'another album of the artist has the name',
      firstAlbum,
      ['a', 'b'],
      {'album': 'EVENING', 'year': 1999},
    ),
    (
      'the album artist changes',
      firstAlbum,
      ['a', 'b'],
      {'album': 'Sunrise', 'year': 1999, 'album_artist': 'Quintet'},
    ),
    (
      'the name is cleared',
      firstAlbum,
      ['a', 'b'],
      {'album': null, 'year': 1999},
    ),
  ]) {
    test('the row stays as it is when $why, taken back or not', () async {
      final h = await EditOutboxHarness.seeded(testDatabase());
      final id = await h.editAll(target, tracks, values);
      expect(await h.shown('a', 'album'), values['album']);
      expect(await h.shown('a', 'year'), 1999);
      expect(await h.albumRows(), _asSynced);
      expect(await h.foundAlbums('Morning'), {3});

      await h.outbox.takeBackBatch(id);
      expect(await h.shown('a', 'album'), 'Morning');
      expect(await h.albumRows(), _asSynced);
    });
  }

  test("an artist's singles stay without a name", () async {
    final h = await EditOutboxHarness.seeded(testDatabase());
    await h.editAll(singles, ['s'], {'album': 'Collected', 'year': 1999});
    expect(await h.shown('s', 'album'), 'Collected');
    final row = (await h.db.select(h.db.albums).get()).singleWhere(
      (a) => a.id == 9,
    );
    expect((row.name, row.year, row.isSingleGrouping), ('', null, true));
    expect(await h.foundAlbums('Collected'), isEmpty);
  });
}

void _sharedNameTests() {
  group('a name that two edits want', () {
    late EditOutboxHarness h;
    setUp(() async => h = await EditOutboxHarness.seeded(testDatabase()));

    test('goes to the album that waited for it once the first edit is taken '
        'back', () async {
      final first = await h.editAll(firstAlbum, ['a', 'b'], {'album': 'New'});
      final second = await h.editAll(otherAlbum, ['c'], {'album': 'new'});
      expect(await h.albumRows(), {3: ('New', 1970), 2: ('Evening', 1980)});

      await h.outbox.takeBackBatch(first);
      expect(await h.albumRows(), {3: ('Morning', 1970), 2: ('new', 1980)});
      expect(await h.foundAlbums('new'), {2});
      await h.outbox.takeBackBatch(second);
      expect(await h.albumRows(), _asSynced);
    });

    test('goes back to the album it came from', () async {
      final first = await h.editAll(firstAlbum, ['a', 'b'], {'album': 'New'});
      await h.editAll(otherAlbum, ['c'], {'album': 'Morning'});
      expect(await h.albumRows(), {3: ('New', 1970), 2: ('Morning', 1980)});

      await h.outbox.takeBackBatch(first);
      expect(await h.albumRows(), _asSynced);
      expect(await h.shown('c', 'album'), 'Morning');
    });
  });
}

void _syncTests() {
  /// Runs one library sync that brings track [uuid] of [album], from 1990.
  Future<void> syncTrack(
    EditOutboxHarness h,
    String uuid, {
    required int albumId,
    required String album,
  }) async {
    final track = trackJson(uuid, revision: 20);
    track['metadata'] = {
      ...track['metadata']! as Map<String, Object?>,
      'artist': 'The Band',
      'album': album,
      'year': 1990,
      'artist_id': 7,
      'album_id': albumId,
    };
    final api = testApiClient(
      'http://test',
      MockClient(
        (_) async => http.Response(
          jsonEncode({
            'changes': [
              {
                'type': 'upsert',
                'revision': 20,
                'uuid_id': uuid,
                'track': track,
              },
            ],
            'nextCursor': null,
            'latestRevision': 20,
          }),
          200,
          headers: {'content-type': 'application/json'},
        ),
      ),
    );
    await testSyncService(
      h.db,
      TracksApi(api: api),
      await seedTestBinding(h.db),
    ).syncChanges();
  }

  test('a sync that gives another album the new name is saved, and the edited '
      'album goes back to its own', () async {
    final h = await EditOutboxHarness.seeded(testDatabase());
    await h.editAll(firstAlbum, ['a', 'b'], {'album': 'Sunrise'});
    await syncTrack(h, 'n', albumId: 4, album: 'Sunrise');
    expect(await h.albumRows(), {..._asSynced, 4: ('Sunrise', 1990)});
    expect(await h.foundAlbums('Sunrise'), {4});
  });

  test("a sync of the edited album keeps the new name on it, and the server's "
      'values are those it goes back to', () async {
    final h = await EditOutboxHarness.seeded(testDatabase());
    final id = await h.editAll(firstAlbum, ['a', 'b'], {'album': 'Sunrise'});
    await syncTrack(h, 'n', albumId: 3, album: 'Good Morning');
    expect(await h.albumRows(), {..._asSynced, 3: ('Sunrise', 1990)});
    await h.outbox.takeBackBatch(id);
    expect(await h.albumRows(), {..._asSynced, 3: ('Good Morning', 1990)});
    expect(await h.foundAlbums('Good'), {3});
  });
}
