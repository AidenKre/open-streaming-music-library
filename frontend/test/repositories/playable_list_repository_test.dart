// The tracks a list stands for, over a real in-memory database. The library
// and what each artist and album plays are described at `seedPlayableLibrary`;
// expected tracks are written out by hand.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/repositories/playable_list_repository.dart';

import '../helpers/fake_clock.dart';
import '../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';
import 'playable_library.dart';

late AppDatabase _db;
late ProviderContainer _container;

void main() {
  setUp(() {
    _db = testDatabase();
    _container = testContainer(db: _db, clock: FakeClock());
  });

  _collectionTests();
  _recentsTests();
  _rankingTests();
  _expiryTests();
  _lengthTests();
}

/// The uuids of the tracks of [list] in one text; null when it has expired.
Future<String?> _tracks(
  PlayableList list, {
  bool downloadedOnly = false,
}) async {
  final uuids = await _container
      .read(playableListRepositoryProvider)
      .trackUuids(list, downloadedOnly: downloadedOnly);
  return uuids?.join();
}

void _collectionTests() {
  group('a list of artists or albums plays the tracks of each in turn:', () {
    for (final (kind, sort, tracks) in [
      (MediaKind.artists, LibrarySort.title, 'fhdebacg'),
      (MediaKind.artists, LibrarySort.dateAdded, 'debacgfh'),
      (MediaKind.artists, LibrarySort.recentlyPlayed, 'fhbacgde'),
      (MediaKind.albums, LibrarySort.title, 'cdebaf'),
      (MediaKind.albums, LibrarySort.artist, 'fdecba'),
      (MediaKind.albums, LibrarySort.year, 'defbac'),
      (MediaKind.albums, LibrarySort.dateAdded, 'decbaf'),
      (MediaKind.albums, LibrarySort.recentlyPlayed, 'fbadec'),
    ]) {
      test('${kind.name} by ${sort.name}', () async {
        await seedPlayableLibrary(_db);
        expect(
          await _tracks(QueryList(ListQuery(kind: kind, sort: sort))),
          tracks,
        );
      });
    }

    test('those a search finds, and those of one artist', () async {
      await seedPlayableLibrary(_db);
      for (final (kind, text, tracks) in [
        (MediaKind.artists, 'cleo', 'bacg'),
        (MediaKind.albums, 'night', 'ba'),
      ]) {
        final query = ListQuery(
          kind: kind,
          sort: LibrarySort.bestMatch,
          searchText: text,
        );
        expect(await _tracks(QueryList(query)), tracks, reason: kind.name);
      }
      final ofCleo = ListQuery(kind: MediaKind.albums, artistId: 1);
      expect(await _tracks(QueryList(ofCleo)), 'cba');
    });

    test('only the downloaded ones with the filter, and when nothing else '
        'can play', () async {
      await seedPlayableLibrary(_db, downloaded: {'b', 'd', 'g'});
      for (final (kind, tracks) in [
        (MediaKind.artists, 'dbg'),
        (MediaKind.albums, 'db'),
      ]) {
        final all = QueryList(ListQuery(kind: kind));
        final filtered = QueryList(
          ListQuery(kind: kind, filter: LibraryFilter.downloaded),
        );
        expect(await _tracks(filtered), tracks, reason: kind.name);
        expect(
          await _tracks(all, downloadedOnly: true),
          tracks,
          reason: kind.name,
        );
      }
    });

    test('only those a filter for a pick keeps', () async {
      await seedPlayableLibrary(_db, downloaded: {'b', 'd', 'g'});
      await (_db.update(_db.trackmetadata)
            ..where((t) => t.uuidId.isIn(['a', 'd', 'h'])))
          .write(const TrackmetadataCompanion(codec: Value('flac')));

      for (final (kind, filter, tracks) in [
        (MediaKind.artists, LibraryFilter.notOnDevice, 'fheac'),
        (MediaKind.albums, LibraryFilter.notOnDevice, 'ceaf'),
        (MediaKind.artists, LibraryFilter.flacOnly, 'hda'),
        (MediaKind.albums, LibraryFilter.flacOnly, 'da'),
      ]) {
        expect(
          await _tracks(QueryList(ListQuery(kind: kind, filter: filter))),
          tracks,
          reason: '${kind.name}, ${filter.name}',
        );
      }
    });

    test('only the downloaded ones of those its own filter keeps, when '
        'nothing else can play', () async {
      await seedPlayableLibrary(_db, downloaded: {'b', 'd', 'g'});
      await (_db.update(_db.trackmetadata)
            ..where((t) => t.uuidId.isIn(['a', 'd', 'h'])))
          .write(const TrackmetadataCompanion(codec: Value('flac')));
      final repository = _container.read(playableListRepositoryProvider);

      for (final (kind, filter, tracks) in [
        (MediaKind.artists, LibraryFilter.notOnDevice, ''),
        (MediaKind.albums, LibraryFilter.notOnDevice, ''),
        (MediaKind.singles, LibraryFilter.notOnDevice, ''),
        (MediaKind.tracks, LibraryFilter.notOnDevice, ''),
        (MediaKind.artists, LibraryFilter.flacOnly, 'd'),
        (MediaKind.albums, LibraryFilter.flacOnly, 'd'),
        (MediaKind.singles, LibraryFilter.flacOnly, ''),
        (MediaKind.tracks, LibraryFilter.flacOnly, 'd'),
      ]) {
        final list = QueryList(ListQuery(kind: kind, filter: filter));
        final reason = '${kind.name}, ${filter.name}';
        expect(
          await _tracks(list, downloadedOnly: true),
          tracks,
          reason: reason,
        );
        expect(await repository.watchTracksIn(list).first, (
          any: true,
          downloaded: tracks.isNotEmpty,
        ), reason: reason);
      }
    });
  });
}

void _recentsTests() {
  group('recently played', () {
    test('plays its artists, albums, singles and tracks in page order, each '
        'track at its first place', () async {
      await seedPlayableTaps(await seedPlayableLibrary(_db));

      expect(await _tracks(await captureRecents(_container)), 'fhdebagc');
      expect(
        await _tracks(
          await captureRecents(
            _container,
            kinds: [MediaKind.tracks, MediaKind.albums],
          ),
        ),
        'fagdchb',
      );
    });

    test('plays only downloaded tracks with the filter, and when nothing else '
        'can play', () async {
      await seedPlayableTaps(
        await seedPlayableLibrary(_db, downloaded: {'b', 'd', 'g'}),
      );

      final filtered = await captureRecents(_container, downloadedOnly: true);
      expect(await _tracks(filtered), 'dbg');
      final all = await captureRecents(_container);
      expect(await _tracks(all, downloadedOnly: true), 'dbg');
    });

    test('a tap after the snapshot changes nothing in it', () async {
      final seed = await seedPlayableLibrary(_db);
      await seedPlayableTaps(seed);
      final list = await captureRecents(_container, kinds: [MediaKind.tracks]);

      await seed.click('track', 'e', at: 2000);
      await seed.click('track', 'h', at: 2001);
      expect(await _tracks(list), 'fagdch');
    });
  });
}

void _rankingTests() {
  group('a ranking', () {
    for (final (kind, tracks, downloaded) in [
      (RankingKind.tracks, 'bhdf', 'bd'),
      (RankingKind.artists, 'fhbacgde', 'bgd'),
      (RankingKind.albums, 'bahdef', 'bd'),
    ]) {
      test('of ${kind.name} plays in rank order, whatever is heard after the '
          'snapshot', () async {
        final seed = await seedPlayableLibrary(
          _db,
          downloaded: {'b', 'd', 'g'},
        );
        final list = await captureRanking(_container, kind);

        await seed.play('e', seconds: 900, at: 400);
        expect(await _tracks(list), tracks);
        expect(await _tracks(list, downloadedOnly: true), downloaded);
      });
    }
  });
}

void _expiryTests() {
  group('no tracks from', () {
    test('recents of which any one snapshot has expired', () async {
      await seedPlayableTaps(await seedPlayableLibrary(_db));
      final old = (await captureRecents(_container)).snapshots;
      await expireSnapshots(_db);
      final current = (await captureRecents(_container)).snapshots;

      expect(await _tracks(RecentlyPlayedList(current)), 'fhdebagc');
      for (var i = 0; i < old.length; i++) {
        final list = RecentlyPlayedList([...current]..[i] = old[i]);
        expect(await _tracks(list), isNull, reason: 'snapshot $i');
      }
    });

    test('a ranking once a track has another artist', () async {
      await seedPlayableLibrary(_db);
      final list = await captureRanking(_container, RankingKind.artists);

      await (_db.update(_db.trackmetadata)..where((t) => t.uuidId.equals('f')))
          .write(const TrackmetadataCompanion(artistId: Value(2)));
      expect(await _tracks(list), isNull);
    });
  });
}

/// More artists than one statement asks about and than a page of any list has.
const _many = 501;

void _lengthTests() {
  test('a list of $_many rows plays them all, of every kind of list', () async {
    await seedTestBinding(_db, reconciled: true);
    String uuid(int i) => 't${'$i'.padLeft(3, '0')}';
    await seedLibrary(_db, [
      for (var i = 1; i <= _many; i++)
        SeedTrack(
          uuid: uuid(i),
          title: 'Song',
          artistId: i,
          artist: 'Artist ${uuid(i)}',
          albumId: i,
          album: 'Album ${uuid(i)}',
        ),
    ]);
    await _db.batch((batch) {
      for (var i = 1; i <= _many; i++) {
        for (final (kind, type, ref) in [
          ('play', 'track', uuid(i)),
          ('clicked', 'track', uuid(i)),
          ('clicked', 'artist', '$testInstanceId:$i'),
        ]) {
          batch.insert(
            _db.historyEvents,
            HistoryEventsCompanion.insert(
              eventUuid: '$kind-$type-$i',
              kind: kind,
              entityType: type,
              entityRef: ref,
              occurredAt: 10000 - i,
              secondsPlayed: Value(kind == 'play' ? 1000.0 - i : null),
              pendingUpload: false,
            ),
          );
        }
      }
    });

    final all = [for (var i = 1; i <= _many; i++) uuid(i)].join();
    final lists = [
      QueryList(ListQuery(kind: MediaKind.artists)),
      QueryList(ListQuery(kind: MediaKind.albums)),
      QueryList(ListQuery(kind: MediaKind.tracks)),
      await captureRecents(_container, kinds: [MediaKind.artists]),
      await captureRecents(_container, kinds: [MediaKind.tracks]),
      await captureRanking(_container, RankingKind.tracks),
      await captureRanking(_container, RankingKind.albums),
    ];
    for (final (i, list) in lists.indexed) {
      expect(await _tracks(list) == all, isTrue, reason: 'list $i');
    }

    await (_db.update(_db.tracks)..where((t) => t.uuidId.equals(uuid(_many))))
        .write(const TracksCompanion(filePath: Value('last.flac')));
    final repository = _container.read(playableListRepositoryProvider);
    for (final (i, list) in lists.indexed) {
      expect(
        await repository.watchTracksIn(list).first,
        (any: true, downloaded: true),
        reason: 'the last row of list $i is downloaded',
      );
      expect(
        await _tracks(list, downloadedOnly: true),
        uuid(_many),
        reason: 'the downloads of list $i',
      );
    }
  });
}
