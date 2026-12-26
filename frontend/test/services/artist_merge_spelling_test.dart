// How a merge of two artists is spelled: as the server will have it when it
// saves the rename, after the queued edits and what a sync brings.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/services/artist_merge_preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';

const _quintet = (4, 'Quintet');
const _sharedAlbum = (1, 'morning');

/// 'Morning' of [theBand] in two spellings: the row has that of 'b', and 'a'
/// was saved last.
const _twoSpellings = [
  SeedTrack(
    uuid: 'b',
    title: 'Dawn',
    artistId: 7,
    artist: 'The Band',
    albumId: 3,
    album: 'Morning',
  ),
  SeedTrack(
    uuid: 'a',
    title: 'Noon',
    artistId: 7,
    artist: 'The Band',
    albumId: 3,
    album: 'MORNING',
    revision: 5,
  ),
  SeedTrack(
    uuid: 'q',
    title: 'Quiet',
    artistId: 4,
    artist: 'Quintet',
    albumId: 1,
    album: 'morning',
  ),
];

Future<ArtistMergePreview?> _preview(EditOutboxHarness h) =>
    h.container.read(artistMergePreviewsProvider).read(theBand, 'quintet');

List<String>? _newNames(ArtistMergePreview? preview) =>
    preview?.renamedAlbums.map((album) => album.newName).toList();

Future<EditOutboxHarness> _app(List<SeedTrack> library) async {
  final db = testDatabase();
  await seedTestBinding(db);
  await seedLibrary(db, library);
  return EditOutboxHarness(db);
}

/// The album row and the track [uuid] on it show [name].
Future<void> _expectAlbum(
  EditOutboxHarness h,
  String uuid,
  int albumId,
  String name,
) async {
  expect((await h.albumRows())[albumId]?.$1, name);
  expect(await h.shown(uuid, 'album'), name);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _serverTableTests();
  _orderTests();
  _queuedRenameTests();
  _conflictTests();
}

void _serverTableTests() {
  // The server's tests read the same file for what it does.
  final table =
      jsonDecode(
            File(
              '../backend/tests/contracts/artist_merges.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;

  for (final merge
      in (table['queued_edits'] as List).cast<Map<String, dynamic>>()) {
    test('the merge is announced and shown as the server writes it once the '
        'queued edits are saved (${merge['id']})', () async {
      final artists = <String, int>{};
      final albums = <String, int>{};
      final library = [
        for (final (i, track)
            in (merge['library'] as List).cast<Map<String, dynamic>>().indexed)
          () {
            final artist = track['artist'] as String;
            final album = track['album'] as String;
            final id = artists[artist.toLowerCase()] ??= artists.length + 1;
            return SeedTrack(
              uuid: track['title'] as String,
              title: track['title'] as String,
              artistId: id,
              artist: artist,
              albumId: albums['$id/${album.toLowerCase()}'] ??=
                  albums.length + 1,
              album: album,
              revision: i + 1,
            );
          }(),
      ];
      final h = await _app(library);
      for (final edit
          in (merge['edits'] as List).cast<Map<String, dynamic>>()) {
        final track = library.firstWhere((t) => t.uuid == edit['title']);
        await h.editTrack(
          track.uuid,
          (edit['fields'] as Map).cast<String, Object?>(),
          baseRevision: track.revision,
        );
      }
      final renamed = library.firstWhere((t) => t.artist == merge['renamed']);
      final artist = ArtistScope(artistId: renamed.artistId);
      final newName = merge['new_name'] as String;
      final previews = h.container.read(artistMergePreviewsProvider);

      final preview = await previews.read(artist, newName);
      expect(preview?.intoName, merge['name']);
      expect(_newNames(preview), merge['renamed_albums']);

      await h.rename(artist, newName);
      final shown = preview!.renamedAlbums.single;
      expect((await h.albumRows())[shown.albumId]?.$1, shown.newName);
      for (final track in library) {
        if (track.artistId != renamed.artistId) continue;
        expect(await h.shown(track.uuid, 'artist'), merge['name']);
        if (track.albumId == shown.albumId) {
          expect(await h.shown(track.uuid, 'album'), shown.newName);
        }
      }
    });
  }
}

void _orderTests() {
  test('the queued edit of a single track is saved before an earlier '
      'batch', () async {
    final h = await _app([
      ...outboxLibrary,
      placedTrack('r', (4, 'QUINTET'), (8, 'Noon')),
      placedTrack('q', _quintet, (1, 'Dusk')),
    ]);
    await h.editAll(
      const AlbumScope(artistId: 4, albumId: 8),
      ['r'],
      {'genre': 'Jazz'},
    );
    await h.editTrack('q', {'genre': 'Jazz'});

    expect((await _preview(h))?.intoName, 'QUINTET');
  });

  test('an edit that is saved and not yet synced counts for the '
      "artist's name", () async {
    final server = EditServer()..add(placedTrack('q', _quintet, _sharedAlbum));
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    await seedLibrary(h.db, [placedTrack('q', _quintet, _sharedAlbum)]);
    await h.sync();
    server.http.onChanges = (_) => throw httpDown;
    await h.editTrack('a', {'artist': 'THE BAND', 'album_artist': 'THE BAND'});
    await h.outbox.flush();
    expect(await h.entries(), isEmpty);

    expect(_newNames(await _preview(h)), ['Morning (THE BAND)']);
  });
}

void _queuedRenameTests() {
  test('a queued merge shows one spelling on the album and its tracks when '
      'the row has an older one', () async {
    final h = await _app(_twoSpellings);

    await h.rename(theBand, 'Quintet');

    await _expectAlbum(h, 'b', 3, 'MORNING (The Band)');
  });

  test('a queued merge takes the spelling that a later sync brings', () async {
    final h = await _app([
      ...outboxLibrary,
      placedTrack('q', _quintet, _sharedAlbum),
    ]);
    final id = await h.rename(theBand, 'Quintet');

    await h.syncTracks([
      const SeedTrack(
        uuid: 'a',
        title: 'Noon',
        artistId: 7,
        artist: 'The Band',
        albumId: 3,
        album: 'MORNING',
        revision: 20,
      ),
    ]);

    await _expectAlbum(h, 'b', 3, 'MORNING (The Band)');
    expect(await h.shown('a', 'album'), 'MORNING (The Band)');
    expect(await h.foundTracks('MORNING Band'), {'a', 'b'});
    await h.takeBack(id);
    expect(await h.shown('a', 'album'), 'MORNING');
    expect(await h.shown('b', 'album'), 'Morning');
  });

  test('a merge that asks gives the names that the tracks have without the '
      'rename', () async {
    final h = await _app(_twoSpellings);
    final id = await h.rename(theBand, 'Quintet');
    final entry = (await h.batchEntry(id)).id;
    await h.syncTracks([
      placedTrack('q', (4, 'Sextet'), (1, 'morning')),
      placedTrack('n', (3, 'Quintet'), (53, 'morning')),
    ]);
    await h.db.takeBatchToSend(
      leavingOut: {},
      syncedTo: 100,
      syncedFor: {entry},
    );

    final preview = await h.container
        .read(artistMergePreviewsProvider)
        .readWaiting(entry);

    expect(_newNames(preview), ['MORNING (The Band)']);
  });
}

void _conflictTests() {
  test('a conflict does not put an older spelling back on the artist, and '
      'neither does Take server', () async {
    final server = EditServer()
      ..change('a', {'artist': 'the band', 'album_artist': 'the band'})
      ..change('b', {'genre': 'Jazz'});
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    await h.sync();
    expect((await h.artists())[7], 'The Band');

    await h.editTrack('a', {'genre': 'Rock'});
    await h.outbox.flush();
    final entry = (await h.entries()).single;
    expect(entry.status, PendingEditStatus.conflicted);
    expect((await h.artists())[7], 'The Band');

    await h.outbox.resolveTakeServer(entry.id);
    expect(await h.entries(), isEmpty);
    expect(await h.shown('a', 'genre'), isNull);
    expect((await h.artists())[7], 'The Band');
  });
}
