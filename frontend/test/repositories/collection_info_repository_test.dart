// What the Get info page of an album or an artist reads: its facts, where the
// name of an artist stands, and which album or artist the tracks are under now.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/collection_facts.dart';
import 'package:frontend/models/ui/collection_info.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/collection_info_repository.dart';

import '../helpers/follow_stream.dart';
import '../helpers/short_timers.dart';
import '../helpers/sync_tombstone.dart';
import '../helpers/test_database.dart';
import 'catalog_seed.dart';

const _air = AlbumScope(artistId: 3, albumId: 8);
const _ann = ArtistScope(artistId: 3);

late AppDatabase _db;
late CatalogSeed _seed;

void main() {
  setUp(() async {
    _db = testDatabase();
    _seed = CatalogSeed(_db);
    await _seed.artist(3, 'Ann');
    await _seed.album(8, artistId: 3, name: 'Air', year: 1999);
  });

  _albumFactTests();
  _artistFactTests();
  _namePlaceTests();
  _followTests();
}

Stream<CollectionInfo?> _watch(CollectionScope opened) =>
    CollectionInfoRepository(_db, BrowseRepository(_db)).watch(opened);

Future<CollectionInfo> _info(CollectionScope opened) async =>
    (await _watch(opened).first)!;

/// Adds a track by Ann, by default to 'Air' and with everything known.
Future<void> _track(
  String uuid, {
  int album = 8,
  String? codec = 'flac',
  double? duration = 60,
  int? masterSize = 1000,
  int createdAt = 500,
  bool downloaded = false,
  bool damaged = false,
  String? quality,
  int disc = 1,
  int? sampleRate = 44100,
  int? bitDepth = 16,
  Set<String> unknown = const {},
}) => _seed.track(
  uuid,
  artistId: 3,
  artistName: 'Ann',
  albumId: album,
  codec: codec,
  duration: duration,
  masterSize: masterSize,
  createdAt: createdAt,
  downloaded: downloaded,
  damaged: damaged,
  quality: quality,
  discNumber: disc,
  sampleRate: sampleRate,
  bitDepth: bitDepth,
  unknown: unknown,
);

void _albumFactTests() {
  group('the facts of an album', () {
    test('are the totals of all its tracks, its codecs with the most common '
        'first, and the day of its newest track', () async {
      await _track('a', codec: 'mp3', duration: 60.5, createdAt: 700);
      await _track('b', codec: 'pcm_s24le', downloaded: true, createdAt: 900);
      await _track('c', codec: 'wav', masterSize: 250, createdAt: 800);
      await _track('d', codec: 'pcm_s16le', damaged: true);
      await _track('e', codec: 'flac');
      expect(
        (await _info(_air)).facts,
        const AlbumInfoFacts(
          trackCount: 5,
          length: Duration(minutes: 5, milliseconds: 500),
          serverBytes: 4250,
          downloadedCount: 1,
          addedAt: 900,
          format: 'WAV 3, FLAC 1, MP3 1',
          discCount: 1,
          downloadedQuality: null,
        ),
      );
    });

    test('leave out the length and the size while one of a track is not known, '
        'and name a codec alone only when all tracks have it', () async {
      await _track('a');
      await _track('b');
      expect(
        (await _info(_air)).facts,
        _factsOfTwo(format: 'FLAC · 16 bit · 44.1 kHz (all 2)'),
      );

      await _track('c', duration: null, codec: null);
      await _track('d', masterSize: null, codec: null);
      final facts = (await _info(_air)).facts as AlbumInfoFacts;
      expect(facts.trackCount, 4);
      expect(facts.length, isNull);
      expect(facts.serverBytes, isNull);
      expect(facts.format, 'FLAC 2');
    });

    test('give the one codec with what its tracks share of bit depth and '
        'sample rate, and with their number when there are several', () async {
      Future<String?> format() async =>
          ((await _info(_air)).facts as AlbumInfoFacts).format;

      await _track('a');
      expect(await format(), 'FLAC · 16 bit · 44.1 kHz');
      await _track('b', bitDepth: 24);
      expect(await format(), 'FLAC · 44.1 kHz (all 2)');
      await _track('c', sampleRate: null);
      expect(await format(), 'FLAC (all 3)');
    });

    test('leave out a bit depth that one track has none of', () async {
      await _track('a');
      await _track('b', bitDepth: null);
      expect(
        ((await _info(_air)).facts as AlbumInfoFacts).format,
        'FLAC · 44.1 kHz (all 2)',
      );
    });

    test('name the quality of the downloads only when all of them have one and '
        'the same', () async {
      Future<String?> quality() async =>
          ((await _info(_air)).facts as AlbumInfoFacts).downloadedQuality;

      await _track('a', downloaded: true, quality: '192');
      await _track('b');
      expect(await quality(), '192 kbps');
      await _track('c', downloaded: true);
      expect(await quality(), isNull);
      await applySyncTombstone(_db, ['c']);
      await _track('d', downloaded: true, quality: 'original');
      expect(await quality(), isNull);
      await applySyncTombstone(_db, ['a']);
      expect(await quality(), 'Original');
    });

    test(
      'count the discs, and none while a track has no disc number',
      () async {
        Future<int?> discs() async =>
            ((await _info(_air)).facts as AlbumInfoFacts).discCount;

        await _track('a');
        await _track('b', disc: 2);
        expect(await discs(), 2);
        await _track('c', unknown: {'disc_number'});
        expect(await discs(), isNull);
      },
    );
  });
}

AlbumInfoFacts _factsOfTwo({required String format}) => AlbumInfoFacts(
  trackCount: 2,
  length: const Duration(minutes: 2),
  serverBytes: 2000,
  downloadedCount: 0,
  addedAt: 500,
  format: format,
  discCount: 1,
  downloadedQuality: null,
);

void _artistFactTests() {
  group('the facts of an artist', () {
    test('are those of the tracks listed under them, with the day of the first '
        'one', () async {
      await _seed.album(5, artistId: 3, name: 'Earth');
      await _seed.album(6, artistId: 3, year: 1990, single: true);
      await _seed.album(7, artistId: 3, year: 1991, single: true);
      await _track('a', createdAt: 700, downloaded: true);
      await _track('b', album: 5, createdAt: 400);
      await _track('c', album: 6, codec: 'mp3', createdAt: 900);
      await _track('d', album: 6);
      await _track('e', album: 7, masterSize: 50);
      await _guestTrack('f');
      expect(
        (await _info(_ann)).facts,
        const ArtistInfoFacts(
          trackCount: 5,
          length: Duration(minutes: 5),
          serverBytes: 4050,
          downloadedCount: 1,
          addedAt: 400,
          albumCount: 2,
          singleCount: 3,
        ),
      );
    });

    test('leave out the length and the size while one is not known', () async {
      await _track('a', duration: null);
      await _track('b', masterSize: null);
      final facts = (await _info(_ann)).facts;
      expect(facts.trackCount, 2);
      expect(facts.length, isNull);
      expect(facts.serverBytes, isNull);
    });
  });
}

/// Adds a track that is by Ann but on an album of Various.
Future<void> _guestTrack(String uuid) async {
  await _seed.artist(4, 'Various');
  await _seed.album(2, artistId: 4, name: 'Hits', year: 1980);
  await _seed.track(uuid, artistId: 4, artistName: 'ann', albumId: 2);
  await _seed.track('other', artistId: 4, artistName: 'Bob', albumId: 2);
}

void _namePlaceTests() {
  group('the places of an artist\'s name', () {
    test('are their albums by year, the albums of others with the name, and '
        'the number of singles', () async {
      await _seed.album(5, artistId: 3, name: 'Earth', year: 1970);
      await _seed.album(1, artistId: 3, name: 'Dawn');
      await _seed.album(6, artistId: 3, single: true);
      await _track('a');
      await _track('b');
      await _track('c', album: 5);
      await _track('d', album: 1);
      await _track('e', album: 6);
      await _track('g', album: 6);
      await _guestTrack('f');
      final info = await _info(_ann) as ArtistInfo;
      expect(
        info.namePlaces,
        NamePlaces(
          albums: [
            _named(5, 'Earth', year: 1970),
            _named(8, 'Air', year: 1999, trackCount: 2),
            _named(1, 'Dawn', year: null),
            _named(2, 'Hits', year: 1980),
          ],
          singleCount: 2,
        ),
      );
      expect(
        {for (final track in info.editedTracks) track.uuidId},
        {'a', 'b', 'c', 'd', 'e', 'f', 'g'},
      );
    });

    test('have no singles for an artist with albums only, and no albums for '
        'one with singles only', () async {
      await _track('a');
      expect(
        (await _info(_ann) as ArtistInfo).namePlaces,
        NamePlaces(albums: [_named(8, 'Air', year: 1999)], singleCount: 0),
      );

      await _seed.artist(9, 'Bea');
      await _seed.album(4, artistId: 9, single: true);
      await _seed.track('s', artistId: 9, artistName: 'Bea', albumId: 4);
      expect(
        (await _info(const ArtistScope(artistId: 9)) as ArtistInfo).namePlaces,
        NamePlaces(albums: const [], singleCount: 1),
      );
    });
  });
}

NamedAlbum _named(
  int id,
  String title, {
  required int? year,
  int trackCount = 1,
}) => NamedAlbum(
  albumId: id,
  title: title,
  year: year,
  coverArtId: null,
  trackCount: trackCount,
);

/// An edit or a sync puts [uuids] on [album].
Future<void> _move(List<String> uuids, AlbumScope album) =>
    (_db.update(_db.trackmetadata)..where((t) => t.uuidId.isIn(uuids))).write(
      TrackmetadataCompanion(
        artistId: Value(album.artistId),
        albumId: Value(album.albumId),
      ),
    );

void _followTests() {
  group('the album or artist that is read', () {
    test(
      'is the one with most of the tracks once the opened one has none, and '
      'the opened one again when they come back',
      withoutShortWaits(() async {
        const five = AlbumScope(artistId: 4, albumId: 5);
        const six = AlbumScope(artistId: 4, albumId: 6);
        const seven = AlbumScope(artistId: 4, albumId: 7);
        await _seed.artist(4, 'Bob');
        for (final AlbumScope(:albumId) in const [five, six, seven]) {
          await _seed.album(albumId, artistId: 4, name: 'Album $albumId');
        }
        for (final uuid in ['a', 'b', 'c', 'd', 'e']) {
          await _track(uuid);
        }
        final next = followStream(_watch(_air).map((info) => info?.scope));
        expect(await next(), _air);

        await _move(['a', 'b'], seven);
        expect(await next(), _air);
        await _db.transaction(() async {
          await _move(['c', 'd'], six);
          await _move(['e'], five);
        });
        expect(await next(), six);

        await _move(['c', 'd'], seven);
        expect(await next(), seven);
        await _move(['b'], _air);
        expect(await next(), _air);
      }),
    );

    test(
      'is another artist after a merge, and none once a sync has removed '
      'the tracks',
      withoutShortWaits(() async {
        await _seed.artist(4, 'Bob');
        await _track('a');
        await _track('b');
        final next = followStream(_watch(_ann).map((info) => info?.scope));
        expect(await next(), _ann);
        await _move(['a', 'b'], const AlbumScope(artistId: 4, albumId: 8));
        expect(await next(), const ArtistScope(artistId: 4));
        await applySyncTombstone(_db, ['a', 'b']);
        expect(await next(), isNull);
      }),
    );
  });
}
