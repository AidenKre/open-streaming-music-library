// A library sync of tracks whose album tag is blank, or has white space around
// the name: the server counts the first among the singles of their artist and
// year, and takes the others by the name alone. An artist's name goes by the
// same rule.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/library_seed.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import '../helpers/test_sync_service.dart';

void main() {
  _orderTests();
  _spacedNameTests();
  _artistNameTests();
}

/// The tracks of the Singles list, and the names of the listed albums.
Future<(List<String>, List<String?>)> _lists(AppDatabase db) async {
  final library = BrowseRepository(db);
  final singles = await library
      .watchTrackRows(ListQuery(kind: MediaKind.singles))
      .first;
  final albums = await library
      .watchAlbumRows(ListQuery(kind: MediaKind.albums))
      .first;
  return (
    [for (final track in singles) track.uuidId],
    [for (final album in albums) album.name],
  );
}

void _orderTests() {
  const ann = (5, 'Ann');
  final none = placedTrack('u1', ann, (52, null), 2020);
  final blank = placedTrack('u2', ann, (52, '  '), 2020);
  final named = placedTrack('u3', ann, (41, ' Ring '), 2020);

  test('a track with a blank album is a single beside those without one, '
      'whichever is synced last, in one page or in two', () async {
    final db = testDatabase();
    final binding = await seedTestBinding(db);
    var revision = 0;
    for (final (what, pages) in [
      (
        'the blank one last',
        [
          [none, named, blank],
        ],
      ),
      (
        'the blank one first',
        [
          [blank, named, none],
        ],
      ),
      (
        'the blank one in a later page',
        [
          [none, named],
          [blank],
        ],
      ),
      (
        'the blank one in an earlier page',
        [
          [blank, named],
          [none],
        ],
      ),
    ]) {
      await syncPages(db, binding, [
        for (final page in pages)
          [
            for (final track in page)
              seedTrackEntry(track, revision: ++revision),
          ],
      ]);
      final (singles, albums) = await _lists(db);
      expect(singles, ['u1', 'u2'], reason: what);
      expect(albums, ['Ring'], reason: what);
    }
  });
}

void _spacedNameTests() {
  test('an album is named without the white space around its tags, whichever '
      'track is synced last', () async {
    const ann = (5, 'Ann');
    final plain = placedTrack('u1', ann, (41, 'Album'), 2020);
    final spaced = placedTrack('u2', ann, (41, 'Album '), 2020);
    for (final page in [
      [plain, spaced],
      [spaced, plain],
    ]) {
      final db = testDatabase();
      await syncPages(db, await seedTestBinding(db), [
        [
          for (final (i, track) in page.indexed)
            seedTrackEntry(track, revision: i + 1),
        ],
      ]);
      final (_, albums) = await _lists(db);
      expect(albums, ['Album'], reason: '${page.last.uuid} last');
    }
  });
}

void _artistNameTests() {
  test('an artist is named without the white space around the tag, and by the '
      "track's artist when the album artist is blank", () async {
    final db = testDatabase();
    SeedTrack track(
      String uuid,
      int id, {
      String? artist,
      String? albumArtist,
    }) => SeedTrack(
      uuid: uuid,
      title: uuid,
      artistId: id,
      artist: '$artist',
      artistTags: (artist: artist, albumArtist: albumArtist),
      albumId: id * 10,
      album: 'Album',
    );
    await syncPages(db, await seedTestBinding(db), [
      [
        for (final (i, seeded) in [
          track('u1', 1, artist: 'Guest', albumArtist: ' Ann '),
          track('u2', 2, artist: 'Bea ', albumArtist: '  '),
        ].indexed)
          seedTrackEntry(seeded, revision: i + 1),
      ],
    ]);

    final artists = await BrowseRepository(
      db,
    ).watchArtistRows(ListQuery(kind: MediaKind.artists)).first;
    expect([for (final artist in artists) artist.name], ['Ann', 'Bea']);
  });
}
