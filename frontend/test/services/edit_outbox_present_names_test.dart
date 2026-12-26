// Waiting edits judged by the names as they are now: in other capitals, after a
// move, a rename given up or made elsewhere, and in the search.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/edit_outbox_harness.dart';
import '../helpers/edit_server.dart';
import '../helpers/library_seed.dart';
import '../helpers/test_database.dart';

/// An artist with an album of the name of [firstAlbum], beside [outboxLibrary].
const _quiet = SeedTrack(
  uuid: 'q',
  title: 'Quiet',
  artistId: 4,
  artist: 'Quintet',
  albumId: 1,
  album: 'morning',
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  _capitalsTests();
  _mergeTests();
  _givenUpRenameTests();
  _presentArtistTests();
  _searchRepairTests();
  _takeServerTests();
}

Future<EditOutboxHarness> _app() async {
  final h = await EditOutboxHarness.seeded(testDatabase());
  await seedLibrary(h.db, const [_quiet]);
  return h;
}

void _capitalsTests() {
  test('an album edit that writes the album artist in other capitals shows its '
      'new name and year on the album at once', () async {
    final h = await _app();
    await h.editAll(
      firstAlbum,
      ['a', 'b'],
      {'album': 'Sunrise', 'year': 1971, 'album_artist': 'the band'},
    );
    expect((await h.albumRows())[3], ('Sunrise', 1971));
    expect(await h.foundAlbums('Sunrise'), {3});
  });
}

void _mergeTests() {
  test('a merge made offline renames the songs that are on a shared album '
      'by their tags, not one that was moved away', () async {
    final h = await _app();
    await h.editTrack('a', {'album': 'Elsewhere'});
    await h.editTrack('c', {'album': 'Morning'});
    // Under another artist by its tags, and still on the row of the album.
    await h.editTrack('s', {'album': 'Morning', 'album_artist': 'Nonet'});
    await h.rename(theBand, 'Quintet');

    expect(await h.shownOnAll('album'), {
      'a': 'Elsewhere',
      'b': 'Morning (The Band)',
      'c': 'Morning (The Band)',
      's': 'Morning',
    });
    expect(await h.foundTracks('Elsewhere'), {'a'});
  });
}

void _givenUpRenameTests() {
  for (final (kind, newName, artistId) in [
    ('a rename', 'Nonet', 7),
    ('a merge', 'Quintet', 4),
  ]) {
    test('a waiting album edit keeps a song moved into the album when $kind '
        'made before it is given up', () async {
      final h = await _app();
      final rename = await h.rename(theBand, newName);
      await h.editTrack('a', {'album': 'Evening'});
      final genre = await h.editAll(
        AlbumScope(artistId: artistId, albumId: 2),
        ['c'],
        {'genre': 'Jazz'},
      );

      await h.refuse(rename);

      expect((await h.revisionsOf(genre)).keys, unorderedEquals(['a', 'c']));
      expect(await h.shown('a', 'genre'), 'Jazz');
    });
  }

  test('a waiting album edit drops a song whose move is given up after '
      'another device renamed the artist', () async {
    final h = await _app();
    await h.editTrack('a', {'album': 'Evening'});
    final genre = await h.editAll(otherAlbum, ['c'], {'genre': 'Jazz'});
    await h.syncTracks([
      placedTrack('a', (7, 'Octet'), (3, 'Morning'), 1970),
      placedTrack('b', (7, 'Octet'), (3, 'Morning'), 1970),
      placedTrack('c', (7, 'Octet'), (2, 'Evening'), 1980),
    ], revision: 20);

    await h.db.rejectEdit((await h.entries()).first.id, 'Refused.');

    expect((await h.revisionsOf(genre)).keys, ['c']);
    expect(await h.shown('a', 'genre'), isNull);
  });
}

void _presentArtistTests() {
  test('an album that got another artist since its page was opened takes the '
      'songs moved into it under that artist', () async {
    final h = await _app();
    await h.syncTracks([
      placedTrack('a', (8, 'Nonet'), (3, 'Morning'), 1970),
      placedTrack('b', (8, 'Nonet'), (3, 'Morning'), 1970),
    ], revision: 20);
    await h.editTrack('c', {'album': 'Morning', 'album_artist': 'Nonet'});

    await h.editTrack('s', {'album': 'Morning', 'album_artist': 'Nonet'});

    final id = await h.editAll(firstAlbum, ['a', 'b'], {'genre': 'Jazz'});

    expect(
      (await h.revisionsOf(id)).keys,
      unorderedEquals(['a', 'b', 'c', 's']),
    );

    // The album goes: a single without a year is not in what is left of it.
    await h.syncTracks([
      placedTrack('a', (8, 'Nonet'), (10, 'Yard'), 1970),
      placedTrack('b', (8, 'Nonet'), (10, 'Yard'), 1970),
    ], revision: 30);
    await h.db.rejectEdit((await h.entries())[1].id, 'Refused.');

    expect((await h.revisionsOf(id)).keys, unorderedEquals(['a', 'b', 'c']));
    expect(await h.shown('s', 'genre'), isNull);
  });
}

void _searchRepairTests() {
  test('an edit and its taking back are saved and found when the search index '
      'does not match the library', () async {
    final h = await _app();
    // An index that holds nothing refuses to delete a row from it.
    Future<void> empty() => h.db.customStatement(
      "INSERT INTO fts_tracks(fts_tracks) VALUES('delete-all')",
    );

    await empty();
    await h.editTrack('a', {'title': 'Changed'});
    expect(await h.shown('a', 'title'), 'Changed');
    expect(await h.foundTracks('Changed'), {'a'});
    expect(await h.foundTracks('Dawn'), {'b'});

    await empty();
    await h.db.rejectEdit((await h.entries()).single.id, 'Refused.');
    expect(await h.foundTracks('Noon'), {'a'});
    expect(await h.foundTracks('Dawn'), {'b'});
  });
}

void _takeServerTests() {
  test('an open search lists the album that Take server brings, with no '
      'other write', () async {
    final server = EditServer();
    final h = await EditOutboxHarness.onServer(testDatabase(), server);
    server.change('a', {'title': 'Theirs'});
    await h.editTrack('a', {'title': 'Mine'});
    await h.outbox.flush();
    final entry = (await h.entries()).single;
    expect(entry.status, PendingEditStatus.conflicted);
    server.change('a', {'album': 'Sunrise'});

    final found = expectLater(
      h.db
          .selectAlbumList(
            ListQuery(kind: MediaKind.albums, searchText: 'Sunrise'),
            orderBy: [AlbumOrderParameter(column: 'id')],
          )
          .watch()
          .map((rows) => [for (final row in rows) row.read<String>('name')]),
      emitsThrough(['Sunrise']),
    );
    await h.outbox.resolveTakeServer(entry.id);
    await found;
  });
}
