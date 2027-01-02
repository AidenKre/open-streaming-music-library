// What the app says before an artist is renamed: whether another artist has
// the name, and what the merge of the two changes.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/services/artist_merge_preview.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

void main() {
  _numberTests();
  _nameTests();
  _serverTableTests();
  _spellingTests();
}

/// The preview of giving artist [artistId] of [library] the name [newName].
Future<ArtistMergePreview?> _preview(
  List<SeedTrack> library,
  int artistId,
  String newName,
) async {
  final db = testDatabase();
  await seedLibrary(db, library);
  return testContainer(db: db)
      .read(artistMergePreviewsProvider)
      .read(ArtistScope(artistId: artistId), newName);
}

SeedTrack _track(
  String uuid, {
  required (int, String) artist,
  required (int, String?) album,
  ({String? artist, String? albumArtist})? tags,
  int revision = 1,
}) => SeedTrack(
  uuid: uuid,
  revision: revision,
  title: 'Title $uuid',
  artistId: artist.$1,
  artist: artist.$2,
  artistTags: tags,
  albumId: album.$1,
  album: album.$2,
  albumIsSingles: album.$2 == null,
);

void _numberTests() {
  test('a merge says how many tracks change, what moves, how many tracks the '
      'other artist then has and which albums get another name', () async {
    const ours = (9, 'Quintet');
    const theirs = (2, 'The Band');
    final library = [
      _track('a', artist: ours, album: (14, 'Live')),
      _track('b', artist: ours, album: (14, 'Live')),
      _track('c', artist: ours, album: (11, 'morning')),
      _track(
        'd',
        artist: ours,
        album: (12, 'Evening'),
        tags: (artist: 'The Band', albumArtist: 'Quintet'), // both artists
      ),
      _track('e', artist: ours, album: (13, null)),
      _track('f', artist: ours, album: (13, null)),
      _track('g', artist: theirs, album: (3, 'Morning')),
      _track('h', artist: theirs, album: (4, 'LIVE')),
      _track(
        'i',
        artist: theirs,
        album: (4, 'LIVE'),
        tags: (artist: ' quintet', albumArtist: 'The Band'), // both artists
      ),
      _track('j', artist: theirs, album: (5, null)),
      _track(
        'k',
        artist: (6, 'Various'),
        album: (7, 'Live'),
        tags: (artist: 'Quintet', albumArtist: 'Various'),
      ),
      _track('l', artist: (8, 'Quintet Trio'), album: (15, 'Morning')),
    ];

    expect(
      await _preview(library, 9, 'the band'),
      ArtistMergePreview(
        into: const ArtistScope(artistId: 2),
        intoName: 'The Band',
        changedTracks: 8, // a to f, i and k
        movedAlbums: 3,
        movedSingles: 2,
        tracksAfterwards: 10, // a to j
        renamedAlbums: const [
          RenamedAlbum(
            albumId: 11,
            oldName: 'morning',
            newName: 'morning (Quintet)',
          ),
          RenamedAlbum(albumId: 14, oldName: 'Live', newName: 'Live (Quintet)'),
        ],
      ),
    );
  });
}

void _nameTests() {
  const library = [
    SeedTrack(uuid: 'a', title: 'A', artistId: 7, artist: 'Zoot', albumId: 1),
    SeedTrack(uuid: 'b', title: 'B', artistId: 3, artist: 'Émile', albumId: 2),
  ];

  test("a name that differs from the artist's own only in case or spaces is "
      'no merge, and neither is a blank one', () async {
    for (final name in ['ZOOT', ' zoot ', 'Zoot', ' ']) {
      expect(await _preview(library, 7, name), isNull, reason: '"$name"');
    }
    expect((await _preview(library, 3, 'zoot'))?.intoName, 'Zoot');
  });
}

/// The library of the server's own test, with the ids a server gives: one for
/// each artist a track is listed under and one for each of their albums.
List<SeedTrack> _libraryOf(List<Map<String, dynamic>> tracks) {
  final artists = <String>[];
  final albums = <String>[];
  int idIn(List<String> known, String key) {
    if (!known.contains(key)) known.add(key);
    return known.indexOf(key) + 1;
  }

  return [
    for (final (i, track) in tracks.indexed)
      () {
        final artist = track['artist'] as String;
        final albumArtist = track['album_artist'] as String?;
        final album = track['album'] as String?;
        final listedUnder = albumArtist ?? artist;
        return _track(
          track['title'] as String,
          artist: (idIn(artists, listedUnder), listedUnder),
          album: (idIn(albums, '$listedUnder/${album?.toLowerCase()}'), album),
          tags: (artist: artist, albumArtist: albumArtist),
          revision: i + 1,
        );
      }(),
  ];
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

  for (final name in (table['names'] as List).cast<Map<String, dynamic>>()) {
    final after = (name['after'] as List).cast<String>();
    test('the name "${name['new_name']}" merges as on the server when there is '
        '"${name['there']}" (${name['id']})', () async {
      final preview = await _preview(
        [
          _track(
            'a',
            artist: (1, name['there'] as String),
            album: (1, 'Theirs'),
          ),
          _track('b', artist: (2, 'Zoot'), album: (2, 'Mine')),
        ],
        2,
        name['new_name'] as String,
      );
      expect(preview?.intoName, after.length == 1 ? after.single : null);
    });
  }

  test("a merge announces the numbers and names of the server's own "
      'test', () async {
    final merge = table['merge'] as Map<String, dynamic>;
    final library = _libraryOf(
      (merge['library'] as List).cast<Map<String, dynamic>>(),
    );
    final renamed = library.firstWhere((t) => t.artist == merge['renamed']);

    final preview = await _preview(
      library,
      renamed.artistId,
      merge['new_name'] as String,
    );

    expect(preview!.changedTracks, (merge['changed_tracks'] as List).length);
    expect(preview.movedAlbums, merge['moved_albums']);
    expect(preview.movedSingles, merge['moved_singles']);
    expect(preview.tracksAfterwards, merge['tracks_afterwards']);
    expect([
      for (final album in preview.renamedAlbums) [album.oldName, album.newName],
    ], merge['renamed_albums']);
  });
}

void _spellingTests() {
  group('the name of an album both artists have', () {
    test('is the one the track saved last spells, and not one a track has '
        'been moved to', () async {
      SharedPreferences.setMockInitialValues({});
      final h = await EditOutboxHarness.onServer(testDatabase(), EditServer());
      await seedLibrary(h.db, [
        placedTrack('q', (4, 'Quintet'), (1, 'morning')),
      ]);
      await h.editTrack('a', {'album': 'MORNING'});
      await h.outbox.flush();
      Future<List<RenamedAlbum>?> renamed() async =>
          (await h.container
                  .read(artistMergePreviewsProvider)
                  .read(theBand, 'Quintet'))
              ?.renamedAlbums;

      expect(await renamed(), const [
        RenamedAlbum(
          albumId: 3,
          oldName: 'MORNING',
          newName: 'MORNING (The Band)',
        ),
      ]);

      h.offline = true;
      await h.editTrack('a', {'album': 'Noon'}, baseRevision: 2);
      expect(await renamed(), const [
        RenamedAlbum(
          albumId: 3,
          oldName: 'Morning',
          newName: 'Morning (The Band)',
        ),
      ]);
    });
  });
}
