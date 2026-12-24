// Queued edits of artists and albums between two pages of a sync, while two
// rows have one name: the one that gives it up and the one that gets it.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/services/artist_merge_preview.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/library_seed.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import '../helpers/test_sync_service.dart';

void main() {
  _artistTests();
  _albumTests();
  _takeBackTests();
}

/// The app with [outboxLibrary] and [more].
Future<EditOutboxHarness> _app([List<SeedTrack> more = const []]) async {
  final h = await EditOutboxHarness.seeded(testDatabase());
  await seedLibrary(h.db, more);
  return h;
}

extension on EditOutboxHarness {
  /// Saves the page of a sync that brings [tracks], from [revision] on.
  Future<void> syncPage(List<SeedTrack> tracks, {int revision = 20}) async =>
      syncEntries(db, await seedTestBinding(db), [
        for (final (i, track) in tracks.indexed)
          seedTrackEntry(track, revision: revision + i),
      ]);

  Future<String> rename(ArtistScope artist, String newName) async =>
      (await outbox.enqueueBatch(
        target: artist,
        tracks: await outbox.tracksToRename(artist),
        edit: const MetadataEdit.empty().set(newArtistNameField, newName),
        writeMode: EditWriteMode.dbOnly,
      ))!;

  Future<Map<int, String>> artists() async => {
    for (final row in await db.select(db.artists).get()) row.id: row.name,
  };

  /// The artist and album that [uuids] are listed under.
  Future<List<(int?, int?)>> places(List<String> uuids) async {
    final rows = {
      for (final row in await db.select(db.trackmetadata).get())
        row.uuidId: (row.artistId, row.albumId),
    };
    return [for (final uuid in uuids) rows[uuid]!];
  }
}

void _artistTests() {
  // Quintet (4) becomes Sextet, a new artist gets its name, and in the same
  // way the name of its album and its singles of no year go to new ids.
  const old = (4, 'Quintet');
  const firstPage = [
    ('n', (12, 'Quintet'), (14, 'Night')),
    ('o', old, (13, 'Morning')),
    ('p', old, (15, null)),
  ];

  late EditOutboxHarness h;
  setUp(() async {
    h = await _app([
      placedTrack('q', old, (1, 'morning')),
      placedTrack('r', old, (8, null)),
    ]);
    await h.syncPage([
      for (final (uuid, artist, album) in firstPage)
        placedTrack(uuid, artist, album),
    ]);
  });

  test('a new name that two artists have merges into the one with the lowest '
      'id, and gives each album that shares a name one new name', () async {
    const renamed = [
      RenamedAlbum(
        albumId: 3,
        oldName: 'Morning',
        newName: 'Morning (The Band)',
      ),
    ];
    final previews = h.container.read(artistMergePreviewsProvider);
    for (final name in ['quintet', 'Quintet']) {
      final preview = await previews.read(theBand, name);
      expect(preview?.into, const ArtistScope(artistId: 4), reason: name);
      expect(preview?.renamedAlbums, renamed, reason: name);
    }

    await h.rename(theBand, 'quintet');
    expect(await h.artists(), {4: 'Quintet', 12: 'Quintet'});
    expect(await h.places(['a', 'c', 's']), [(4, 3), (4, 2), (4, 8)]);
    expect((await h.albumRows())[3], ('Morning (The Band)', 1970));
  });

  test('a waiting merge goes to the artist who keeps the name once the next '
      'page is saved, and taken back it leaves what the server has', () async {
    final id = await h.rename(theBand, 'Quintet');
    expect(await h.places(['a']), [(4, 3)]);

    await h.syncPage([
      placedTrack('q', (4, 'Sextet'), (1, 'Evening')),
      placedTrack('o', (4, 'Sextet'), (13, 'Morning')),
      placedTrack('r', (4, 'Sextet'), (15, null)),
      placedTrack('p', (4, 'Sextet'), (15, null)),
    ], revision: 30);
    expect(await h.artists(), {4: 'Sextet', 12: 'Quintet'});
    expect(await h.places(['a', 's']), [(12, 3), (12, 9)]);
    expect((await h.albumRows())[3], ('Morning', 1970));

    await h.takeBack(id);
    expect(await h.artists(), {4: 'Sextet', 7: 'The Band', 12: 'Quintet'});
    expect(await h.places(['a', 's', 'r']), [(7, 3), (7, 9), (4, 15)]);
  });

  test('an artist whose name another one has too is not merged when its own '
      'name changes only in case', () async {
    final previews = h.container.read(artistMergePreviewsProvider);
    for (final id in [4, 12]) {
      final artist = ArtistScope(artistId: id);
      expect(await previews.read(artist, 'QUINTET'), isNull, reason: '$id');
    }
    await h.rename(const ArtistScope(artistId: 12), 'QUINTET');
    expect(await h.artists(), {4: 'Quintet', 7: 'The Band', 12: 'QUINTET'});
  });
}

void _albumTests() {
  test('an album is not shown under a name that two others have, and one of '
      'those two shows its new year', () async {
    final h = await _app();
    await h.editAll(otherAlbum, ['c'], {'year': 1999});
    await h.syncPage([
      placedTrack('n', (7, 'The Band'), (22, 'Evening'), 1990),
    ]);
    const between = {
      3: ('Morning', 1970),
      2: ('Evening', 1999),
      22: ('Evening', 1990),
    };
    expect(await h.albumRows(), between);

    final id = await h.editAll(firstAlbum, ['a', 'b'], {'album': 'EVENING'});
    expect(await h.albumRows(), between);
    expect(await h.shown('a', 'album'), 'EVENING');

    await h.syncPage([
      placedTrack('c', (7, 'The Band'), (2, 'Dusk'), 1980),
    ], revision: 30);
    final synced = {...between, 2: ('Dusk', 1999)};
    expect(await h.albumRows(), synced);
    await h.takeBack(id);
    expect(await h.albumRows(), synced);
  });
}

void _takeBackTests() {
  test('an edit that is taken back leaves the album and the artist that have '
      'the old name by now', () async {
    final h = await _app();
    final album = await h.editAll(firstAlbum, ['a', 'b'], {'album': 'Sunrise'});
    final artist = await h.rename(theBand, 'Octet');
    await h.syncPage([
      placedTrack('n', (7, 'The Band'), (22, 'Morning'), 1990),
      placedTrack('o', (12, 'The Band'), (23, 'Noon'), 1991),
    ]);
    expect(await h.artists(), {7: 'Octet', 12: 'The Band'});

    await h.takeBack(artist);
    await h.takeBack(album);
    expect(await h.artists(), {7: 'The Band', 12: 'The Band'});
    expect(await h.albumRows(), {
      3: ('Morning', 1970),
      2: ('Evening', 1980),
      22: ('Morning', 1990),
      23: ('Noon', 1991),
    });
    expect(await h.foundArtists('Band'), {7, 12});
    expect(await h.foundAlbums('Morning'), {3, 22});
  });
}
