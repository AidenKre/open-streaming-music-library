// Which names a search text finds, on the search page and in the lists: names
// of scripts without spaces, of letters with two marks and of signs alone.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/repositories/browse_repository.dart';

import '../helpers/test_database.dart';
import 'catalog_seed.dart';
import 'list_row_keys.dart';

late AppDatabase _db;
late BrowseRepository _repo;
late CatalogSeed _seed;

void main() {
  setUp(() {
    _db = testDatabase();
    _repo = BrowseRepository(_db);
    _seed = CatalogSeed(_db);
  });

  _unspacedScriptTests();
  _accentTests();
  _signTests();
}

/// What a search finds: artist ids, album ids and track uuids.
typedef _Found = (List<int> artists, List<int> albums, List<String> tracks);

const _Found _nothing = ([], [], []);

/// Expects the search page and the lists by best match to find [expected] for
/// [text], in this order, and the lists by name and their counts the same rows.
Future<void> _expectFound(
  String text,
  _Found expected, {
  bool downloaded = false,
}) async {
  final (artists, albums, tracks) = expected;
  final page = await _repo.search(text, downloadedOnly: downloaded);
  expect(
    [
      [for (final artist in page.artists) artist.id],
      [for (final album in page.albums) album.id],
      [for (final track in page.tracks) track.uuidId],
    ],
    [artists, albums, tracks],
    reason: '"$text" on the search page',
  );
  for (final (kind, rows) in <(MediaKind, List<Object>)>[
    (MediaKind.artists, artists),
    (MediaKind.albums, albums),
    (MediaKind.tracks, tracks),
  ]) {
    ListQuery by(LibrarySort sort) => ListQuery(
      kind: kind,
      sort: sort,
      searchText: text,
      filter: LibraryFilter.ofDownloadedOnly(downloaded),
    );
    final reason = '"$text" in the list of ${kind.name}';
    final best = by(LibrarySort.bestMatch);
    expect(await watchRowKeys(_repo, best).first, rows, reason: reason);
    final byName = by(LibrarySort.title);
    expect(
      await watchRowKeys(_repo, byName).first,
      unorderedEquals(rows),
      reason: '$reason, by name',
    );
    expect(await _repo.watchCount(byName).first, rows.length, reason: reason);
  }
}

/// An artist with one album, and one track of it.
Future<void> _addTrack(
  String uuid,
  (int, String) artist,
  (int, String) album,
  String title, {
  bool downloaded = false,
}) async {
  await _seed.artist(artist.$1, artist.$2);
  await _seed.album(album.$1, artistId: artist.$1, name: album.$2);
  await _seed.track(
    uuid,
    artistId: artist.$1,
    albumId: album.$1,
    artistName: artist.$2,
    albumName: album.$2,
    title: title,
    downloaded: downloaded,
  );
}

void _unspacedScriptTests() {
  test('a name in Japanese, Chinese or Thai is found by any part of it, and '
      'not by its characters in another order', () async {
    await _addTrack('a', (3, '椎名林檎'), (30, '無罪モラトリアム'), '丸の内サディスティック');
    await _addTrack('b', (2, 'AKB48'), (20, 'Best'), '恋するフォーチュンクッキー');
    await _addTrack('c', (1, 'คาราบาว'), (10, '梦醒时分'), 'Live 現場');
    await _db.rebuildFtsIndexes();

    await _expectFound('林檎', ([3], [30], ['a']));
    await _expectFound('椎名', ([3], [30], ['a']));
    await _expectFound('クッキー', ([], [], ['b']));
    await _expectFound('บาว', ([1], [10], ['c']));
    await _expectFound('时分', ([], [10], ['c']));
    await _expectFound('liv 現場', ([], [], ['c']));
    for (final text in ['檎林', '椎林', 'クキー']) {
      await _expectFound(text, _nothing);
    }
  });
}

void _accentTests() {
  test('letters are found without their accents, one with two marks '
      'too', () async {
    await _addTrack('a', (2, 'Tuyết Nguyễn'), (20, 'Sài Gòn'), 'Nắng');
    await _addTrack('b', (1, 'Björk'), (10, 'Début'), 'Jóga');
    await _db.rebuildFtsIndexes();

    await _expectFound('tuyet nguyen', ([2], [20], ['a']));
    await _expectFound('Tuyết', ([2], [20], ['a']));
    await _expectFound('nang', ([], [], ['a']));
    await _expectFound('bjork', ([1], [10], ['b']));
  });
}

/// Names of signs, the shortest ones with the highest ids.
Future<void> _seedSigns() async {
  await _addTrack('a', (4, '!!!'), (40, 'Myth Takes'), 'Heart of Hearts');
  await _addTrack(
    'b',
    (3, '!!! Tribute'),
    (30, 'Hits'),
    'One',
    downloaded: true,
  );
  await _addTrack('c', (2, 'Ed Sheeran'), (20, '÷'), 'Dive', downloaded: true);
  await _addTrack('d', (1, 'Wham'), (10, '100%'), 'Tears ÷ Two');
  await _db.rebuildFtsIndexes();
}

void _signTests() {
  test('a text of signs finds the names that contain it, the shortest first, '
      'and no others', () async {
    await _seedSigns();

    await _expectFound('!!!', ([4, 3], [40, 30], ['b', 'a']));
    await _expectFound(' ÷ ', ([], [20], ['c', 'd']));
    await _expectFound('%', ([], [10], ['d']));
    await _expectFound('_', _nothing);
    await _expectFound('😀', _nothing);
    // With a letter the signs are left out, as ever.
    await _expectFound('wham!', ([1], [10], ['d']));

    final capped = await _repo.search('!!!', limitPerType: 1);
    expect(capped.artists.single.id, 4);
    expect((capped.moreArtists, capped.moreTracks), (true, true));
    final all = await _repo.search('÷', limitPerType: 2);
    expect((all.moreAlbums, all.moreTracks), (false, false));
  });

  test('of the names that contain the signs, the Downloaded filter keeps those '
      'with a downloaded track', () async {
    await _seedSigns();

    await _expectFound('!!!', ([3], [30], ['b']), downloaded: true);
    await _expectFound('÷', ([], [20], ['c']), downloaded: true);
  });

  test('spaces alone find nothing on the search page and leave a list whole, '
      'where a sign between them is looked for', () async {
    await _seedSigns();

    final page = await _repo.search('  \t ');
    expect([...page.artists, ...page.albums, ...page.tracks], isEmpty);
    Future<List<Object>> albums(String text) => watchRowKeys(
      _repo,
      ListQuery(kind: MediaKind.albums, searchText: text),
    ).first;
    expect(await albums('  \t '), [10, 30, 40, 20]);
    expect(await albums(' ÷\t '), [20]);
  });
}
