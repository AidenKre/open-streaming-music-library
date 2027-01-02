// A library sync whose changes give a name up and use it again: an artist's,
// an album's, or an artist's singles of one year. The rows end as the server
// has them, and between two pages both rows that have the name are there.
import 'dart:math';

import 'package:drift/drift.dart' show QueryRow, TableInfo;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/repositories/collection_ordering.dart';

import '../helpers/library_seed.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_database.dart';
import '../helpers/test_sync_service.dart';

void main() {
  _caseTests();
  _readerTests();
  _randomTests();
}

/// The artists by id, and the artist, name and year of each album; the name of
/// singles is null.
typedef _Rows = Map<String, Map<int, Object?>>;

Future<_Rows> _rowsOf(AppDatabase db) async => {
  'artists': {for (final a in await db.select(db.artists).get()) a.id: a.name},
  'albums': {
    for (final a in await db.select(db.albums).get())
      a.id: (a.artistId, a.isSingleGrouping ? null : a.name, a.year),
  },
};

typedef _Case = ({
  String what,
  List<SeedTrack> before,

  /// What the server changed, in two halves, and the rows once only that half
  /// is saved.
  (List<SeedTrack>, _Rows) oneHalf,
  (List<SeedTrack>, _Rows) otherHalf,
  _Rows after,
});

final _cases = <_Case>[
  (
    what: 'an artist gets another name and a new one gets the old name',
    before: [placedTrack('u1', (5, 'Abba'), (50, 'Arrival'))],
    oneHalf: (
      [placedTrack('u2', (8, 'ABBA'), (80, 'Ring'))],
      {
        'artists': {5: 'Abba', 8: 'ABBA'},
        'albums': {50: (5, 'Arrival', null), 80: (8, 'Ring', null)},
      },
    ),
    otherHalf: (
      [placedTrack('u1', (5, 'Zebra'), (50, 'Arrival'))],
      {
        'artists': {5: 'Zebra'},
        'albums': {50: (5, 'Arrival', null)},
      },
    ),
    after: {
      'artists': {5: 'Zebra', 8: 'ABBA'},
      'albums': {50: (5, 'Arrival', null), 80: (8, 'Ring', null)},
    },
  ),
  (
    what: 'two artists swap names',
    before: [
      placedTrack('u1', (5, 'Abba'), (50, 'Arrival')),
      placedTrack('u2', (8, 'Zappa'), (80, 'Ring')),
    ],
    oneHalf: (
      [placedTrack('u1', (5, 'Zappa'), (50, 'Arrival'))],
      {
        'artists': {5: 'Zappa', 8: 'Zappa'},
        'albums': {50: (5, 'Arrival', null), 80: (8, 'Ring', null)},
      },
    ),
    otherHalf: (
      [placedTrack('u2', (8, 'Abba'), (80, 'Ring'))],
      {
        'artists': {5: 'Abba', 8: 'Abba'},
        'albums': {50: (5, 'Arrival', null), 80: (8, 'Ring', null)},
      },
    ),
    after: {
      'artists': {5: 'Zappa', 8: 'Abba'},
      'albums': {50: (5, 'Arrival', null), 80: (8, 'Ring', null)},
    },
  ),
  (
    what: 'an album gets another name and a new one of its artist the old name',
    before: [placedTrack('u1', (5, 'Abba'), (50, 'Live'))],
    oneHalf: (
      [placedTrack('u2', (5, 'Abba'), (80, 'live'))],
      {
        'artists': {5: 'Abba'},
        'albums': {50: (5, 'Live', null), 80: (5, 'live', null)},
      },
    ),
    otherHalf: (
      [placedTrack('u1', (5, 'Abba'), (50, 'Home'))],
      {
        'artists': {5: 'Abba'},
        'albums': {50: (5, 'Home', null)},
      },
    ),
    after: {
      'artists': {5: 'Abba'},
      'albums': {50: (5, 'Home', null), 80: (5, 'live', null)},
    },
  ),
  (
    what: "an artist's singles of a year move to another id",
    before: [
      placedTrack('u1', (5, 'Abba'), (90, null), 2001),
      placedTrack('u2', (5, 'Abba'), (90, null), 2001),
    ],
    oneHalf: (
      [placedTrack('u1', (5, 'Abba'), (70, null), 2001)],
      {
        'artists': {5: 'Abba'},
        'albums': {70: (5, null, 2001), 90: (5, null, 2001)},
      },
    ),
    otherHalf: (
      [placedTrack('u2', (5, 'Abba'), (70, null), 2001)],
      {
        'artists': {5: 'Abba'},
        'albums': {70: (5, null, 2001), 90: (5, null, 2001)},
      },
    ),
    after: {
      'artists': {5: 'Abba'},
      'albums': {70: (5, null, 2001)},
    },
  ),
  (
    what: 'all that an artist has moves to a new one of the same name',
    before: [
      placedTrack('u1', (5, 'Abba'), (50, 'Live')),
      placedTrack('u2', (5, 'Abba'), (50, 'Live')),
    ],
    oneHalf: (
      [placedTrack('u1', (8, 'Abba'), (80, 'Live'))],
      {
        'artists': {5: 'Abba', 8: 'Abba'},
        'albums': {50: (5, 'Live', null), 80: (8, 'Live', null)},
      },
    ),
    otherHalf: (
      [placedTrack('u2', (8, 'Abba'), (80, 'Live'))],
      {
        'artists': {5: 'Abba', 8: 'Abba'},
        'albums': {50: (5, 'Live', null), 80: (8, 'Live', null)},
      },
    ),
    after: {
      'artists': {8: 'Abba'},
      'albums': {80: (8, 'Live', null)},
    },
  ),
];

Future<AppDatabase> _library(List<SeedTrack> tracks) async {
  final db = testDatabase();
  await seedLibrary(db, tracks);
  return db;
}

/// Syncs [pages], numbered from [revision] on.
Future<void> _sync(
  AppDatabase db,
  List<List<SeedTrack>> pages, {
  int revision = 10,
  Future<void> Function()? betweenPages,
}) async {
  var next = revision;
  await syncPages(db, await seedTestBinding(db), [
    for (final page in pages)
      [for (final track in page) seedTrackEntry(track, revision: next++)],
  ], betweenPages: betweenPages);
}

void _caseTests() {
  for (final c in _cases) {
    test('${c.what}: the rows are as the server has them after a sync, and '
        'none is missing between two pages', () async {
      for (final (first, second) in [
        (c.oneHalf, c.otherHalf),
        (c.otherHalf, c.oneHalf),
      ]) {
        final order = 'first ${first.$1.single.uuid}';
        final paged = await _library(c.before);
        _Rows? between;
        await _sync(paged, [
          first.$1,
          second.$1,
        ], betweenPages: () async => between = await _rowsOf(paged));
        expect(between, first.$2, reason: 'between the pages, $order');
        expect(await _rowsOf(paged), c.after, reason: 'two pages, $order');

        final whole = await _library(c.before);
        await _sync(whole, [
          [...first.$1, ...second.$1],
        ]);
        expect(await _rowsOf(whole), c.after, reason: 'one page, $order');
      }
    });
  }
}

void _readerTests() {
  test('between two pages the lists and the search have both artists and both '
      'albums of one name, and a name is suggested once', () async {
    final db = await _library([
      placedTrack('u1', (8, 'Abba'), (80, 'Arrival')),
    ]);
    await _sync(db, [
      [
        placedTrack('u2', (5, 'Abba'), (50, 'Ring')),
        placedTrack('u3', (8, 'Abba'), (60, 'Arrival')),
      ],
    ]);

    List<int> ids(List<QueryRow> rows) => [
      for (final row in rows) row.read<int>('id'),
    ];
    final artists = db.watchArtists(orderBy: CollectionOrdering.artistsByName);
    expect(ids(await artists.first), [5, 8]);
    expect(
      ids(
        await db.getAlbums(
          artistId: 8,
          orderBy: CollectionOrdering.artistAlbums,
        ),
      ),
      [60, 80],
    );
    expect(ids(await db.getAlbums(artistId: 5)), [50]);
    expect(ids((await db.getSearchResults('abba')).artists), {5, 8});
    expect(ids((await db.getSearchResults('arrival')).albums), {60, 80});
    expect(await db.artistSuggestions('ab'), ['Abba']);
    expect(await db.albumSuggestions('arr'), ['Arrival']);
  });
}

/// A server where no two artists have one name, no two albums of an artist
/// either, and an artist has one group of singles for a year, which changes who
/// has them.
class _Server {
  _Server(this._random);

  final Random _random;
  final _artists = {5: 'Abba', 8: 'Zappa', 9: 'Moby'};
  final _albums = <int, (int, String?, int?)>{
    50: (5, 'Live', null),
    51: (5, 'Home', null),
    52: (5, null, 2001),
    80: (8, 'Live', null),
    81: (8, null, 2001),
    90: (9, 'Home', null),
  };
  late final _albumOf = {
    for (var i = 0; i < 12; i++) 'u$i': _albums.keys.elementAt(i % 6),
  };
  int _lastId = 100;

  T _pick<T>(Iterable<T> from) => from.elementAt(_random.nextInt(from.length));

  Map<String, SeedTrack> get tracks => {
    for (final MapEntry(key: uuid, value: id) in _albumOf.entries)
      uuid: placedTrack(
        uuid,
        (_albums[id]!.$1, _artists[_albums[id]!.$1]!),
        (id, _albums[id]!.$2),
        _albums[id]!.$3,
      ),
  };

  _Rows get rows => {'artists': _artists, 'albums': _albums};

  void change() {
    switch (_random.nextInt(4)) {
      case 0:
        _swapArtists(_pick(_artists.keys), _pick(_artists.keys));
      case 1:
        _giveNameToNewArtist(_pick(_albums.keys));
      case 2:
        _giveNameToNewAlbum(_pick(_albumOf.keys));
      case _:
        final id = _pick(_albums.keys);
        final artist = _albums[id]!.$1;
        final ofArtist = _albums.keys.where((a) => _albums[a]!.$1 == artist);
        _swapAlbums(id, _pick(ofArtist));
    }
    _albums.removeWhere((id, _) => !_albumOf.containsValue(id));
    _artists.removeWhere((id, _) => !_albums.values.any((a) => a.$1 == id));
  }

  void _swapArtists(int one, int other) {
    final name = _artists[one]!;
    _artists[one] = _artists[other]!;
    _artists[other] = name;
  }

  void _swapAlbums(int one, int other) {
    final album = _albums[one]!;
    _albums[one] = _albums[other]!;
    _albums[other] = album;
  }

  /// The new artist gets [album] too.
  void _giveNameToNewArtist(int album) {
    final (artist, name, year) = _albums[album]!;
    final id = ++_lastId;
    _artists[id] = _artists[artist]!;
    _artists[artist] = 'Artist $id';
    _albums[album] = (id, name, year);
  }

  /// The new album, or the new singles of the year, get the track too.
  void _giveNameToNewAlbum(String uuid) {
    final old = _albumOf[uuid]!;
    final (artist, name, _) = _albums[old]!;
    final id = ++_lastId;
    _albums[id] = _albums[old]!;
    _albums[old] = (artist, name == null ? null : 'Album $id', id);
    _albumOf[uuid] = id;
  }
}

/// What is wrong with [db] while a sync is under way: a track without the row
/// of its artist or album, or a row that no track uses.
Future<List<String>> _strayRows(AppDatabase db) async {
  final tracks = await db.select(db.trackmetadata).get();
  Future<List<String>> strays(
    TableInfo<dynamic, dynamic> table,
    Set<int> used,
  ) async {
    final rows = {
      for (final row
          in await db
              .customSelect('SELECT id FROM ${table.actualTableName}')
              .get())
        row.read<int>('id'),
    };
    return [
      for (final id in used.difference(rows))
        '${table.actualTableName} $id is missing',
      for (final id in rows.difference(used))
        '${table.actualTableName} $id is not used',
    ];
  }

  return [
    ...await strays(db.artists, {for (final t in tracks) t.artistId!}),
    ...await strays(db.albums, {for (final t in tracks) t.albumId!}),
  ];
}

void _randomTests() {
  test('names that change hands again and again, in pages of any size, never '
      'leave a track without its artist and album, and end as the server has '
      'them', () async {
    for (var seed = 0; seed < 8; seed++) {
      final random = Random(seed);
      final server = _Server(random);
      final db = await _library([...server.tracks.values]);
      var revision = 10;
      for (var step = 0; step < 10; step++) {
        final before = server.tracks;
        for (var i = 0; i <= random.nextInt(4); i++) {
          server.change();
        }
        String shown(SeedTrack t) =>
            '${seedTrackJson(t)['metadata']} ${t.albumYear}';
        final changed = [
          for (final track in server.tracks.values)
            if (shown(track) != shown(before[track.uuid]!)) track,
        ]..shuffle(random);
        if (changed.isEmpty) continue;
        final pages = <List<SeedTrack>>[[]];
        for (final track in changed) {
          if (pages.last.isNotEmpty && random.nextBool()) pages.add([]);
          pages.last.add(track);
        }

        final strays = <String>[];
        await _sync(
          db,
          pages,
          revision: revision,
          betweenPages: () async => strays.addAll(await _strayRows(db)),
        );
        revision += changed.length;

        final run = 'run $seed, step $step';
        expect(strays, isEmpty, reason: run);
        expect(await _rowsOf(db), server.rows, reason: run);
        for (final name in {...server._artists.values}) {
          expect(
            [
              for (final row in (await db.getSearchResults(name)).artists)
                row.read<String>('name'),
            ],
            contains(name),
            reason: run,
          );
        }
      }
    }
  });
}
