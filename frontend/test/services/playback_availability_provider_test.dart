import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/download_providers.dart';
import '../helpers/library_seed.dart'
    show SeedTrack, markDownloaded, seedLibrary;
import '../helpers/run_async_until.dart';
import '../helpers/test_offline.dart';

/// Real in-memory DB whose batched count queries can be held open and are
/// counted, to prove "unknown while loading" and "one grouped query".
class _GatedDb extends AppDatabase {
  _GatedDb() : super(NativeDatabase.memory());

  Completer<void>? gate;
  int albumCountQueries = 0;
  int artistCountQueries = 0;

  /// The count queries that have not ended.
  int countsUnderWay = 0;

  Future<T> _held<T>(Future<T> Function() count) async {
    countsUnderWay++;
    try {
      await gate?.future;
      return await count();
    } finally {
      countsUnderWay--;
    }
  }

  @override
  Future<Map<int, ({int total, int downloaded})>> getAllAlbumDownloadCounts() {
    albumCountQueries++;
    return _held(super.getAllAlbumDownloadCounts);
  }

  @override
  Future<Map<int, ({int total, int downloaded})>> getAllArtistDownloadCounts() {
    artistCountQueries++;
    return _held(super.getAllArtistDownloadCounts);
  }
}

/// The sync state, published by the test.
class _SyncStates extends TrackSyncNotifier {
  void publish(TrackSyncState next) => state = AsyncData(next);
}

late _GatedDb _db;
late CodecSupport _codecs;
late TestOffline _offline;
late StreamController<int> _versions;
late ProviderContainer _container;
// The cards' subscriptions [_settle] opened, so a test can pause them.
late List<ProviderSubscription<PlaybackAvailability>> _cards;

// Album 1 (artist 1): fully downloaded. Album 2 (artist 1): 1 of 2.
// Album 3 (artist 2): nothing downloaded.
const _seed = [
  SeedTrack(
    uuid: 'a',
    title: 'a',
    artistId: 1,
    artist: 'Ann',
    albumId: 1,
    album: 'One',
    downloaded: true,
  ),
  SeedTrack(
    uuid: 'b',
    title: 'b',
    artistId: 1,
    artist: 'Ann',
    albumId: 2,
    album: 'Two',
    downloaded: true,
  ),
  SeedTrack(
    uuid: 'c',
    title: 'c',
    artistId: 1,
    artist: 'Ann',
    albumId: 2,
    album: 'Two',
    trackNumber: 2,
  ),
  SeedTrack(
    uuid: 'd',
    title: 'd',
    artistId: 2,
    artist: 'Bo',
    albumId: 3,
    album: 'Three',
  ),
];

void main() {
  setUp(() async {
    _db = _GatedDb();
    _cards = [];
    _codecs = const CodecSupport.unknown();
    await seedLibrary(_db, _seed);
    _offline = TestOffline(true);
    _versions = StreamController<int>();
    _container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(_db),
        codecSupportProvider.overrideWith((ref) => _codecs),
        offlineModeProvider.overrideWith(() => _offline),
        downloadStatusVersionProvider.overrideWith((ref) => _versions.stream),
        trackSyncProvider.overrideWith(_SyncStates.new),
      ],
    );
    _versions.add(0);
  });

  tearDown(() async {
    _container.dispose();
    // Not awaited: a never-listened single-subscription controller's close()
    // only completes once someone listens.
    unawaited(_versions.close());
    await _db.close();
  });

  _batchedCountTests();
  _syncTests();
  _reloadTests();
  _scopeTests();
  _codecTests();
}

PlaybackAvailability _read(LibraryScope scope) =>
    _container.read(playbackAvailabilityProvider(scope));

/// Keeps the auto-dispose family element alive and lets it settle.
Future<PlaybackAvailability> _settle(LibraryScope scope) async {
  _cards.add(_container.listen(playbackAvailabilityProvider(scope), (_, _) {}));
  final counts = switch (scope) {
    AlbumScope(:final albumId) => albumDownloadCountsProvider(albumId),
    ArtistScope(:final artistId) => artistDownloadCountsProvider(artistId),
    _ => null,
  };
  if (counts != null) {
    final sub = _container.listen(counts, (_, _) {});
    // The counts keep their last value while they are read again, so the end
    // of the query is what tells that they are new.
    await turnsUntil(
      () => _db.countsUnderWay == 0 && !sub.read().isLoading,
      reason: 'the counts of $scope',
    );
    expect(sub.read().hasError, isFalse, reason: '${sub.read()}');
    sub.close();
  }
  await _container.pump();
  return _read(scope);
}

/// A sync (or single-track refresh) starts and ends; the download counter
/// does not move.
Future<void> _runSync() async {
  await _container.read(trackSyncProvider.future);
  final sync = _container.read(trackSyncProvider.notifier) as _SyncStates;
  sync.publish(const TrackSyncState(isSyncing: true));
  await _container.pump();
  sync.publish(const TrackSyncState());
  await _container.pump();
}

/// Album 1 (artist 1) gains a track that is not downloaded.
Future<void> _addTrackToAlbumOne() => seedLibrary(_db, const [
  SeedTrack(
    uuid: 'e',
    title: 'e',
    artistId: 1,
    artist: 'Ann',
    albumId: 1,
    album: 'One',
    trackNumber: 2,
  ),
]);

void _batchedCountTests() {
  test('unknown while the batched counts load, never zero', () async {
    _db.gate = Completer<void>();
    const album = AlbumScope(artistId: 1, albumId: 1);
    _container.listen(playbackAvailabilityProvider(album), (_, _) {});
    expect(_read(album), const PlaybackAvailability.unknown(offline: true));
    expect(_read(album).canPlay, isFalse);
    _db.gate!.complete();
    expect(
      await _settle(album),
      PlaybackAvailability.of(offline: true, downloaded: 1, total: 1),
    );
  });

  test('album and artist scopes come from the batched counts', () async {
    expect(
      (await _settle(const AlbumScope(artistId: 1, albumId: 1))).coverage,
      LocalCoverage.downloaded,
    );
    final afterFirstCard = _db.albumCountQueries;
    expect(
      (await _settle(const AlbumScope(artistId: 1, albumId: 2))).coverage,
      LocalCoverage.partial,
    );
    expect(
      (await _settle(const AlbumScope(artistId: 2, albumId: 3))).coverage,
      LocalCoverage.remote,
    );
    expect(
      (await _settle(const ArtistScope(artistId: 1))).coverage,
      LocalCoverage.partial,
    );
    final afterFirstArtist = _db.artistCountQueries;
    expect(
      (await _settle(const ArtistScope(artistId: 2))).coverage,
      LocalCoverage.remote,
    );
    // More cards never mean more queries: one grouped read serves them all.
    expect(_db.albumCountQueries, afterFirstCard);
    expect(_db.artistCountQueries, afterFirstArtist);
  });

  test('an album missing from the counts map is unknown, not 0/0', () async {
    // An album the counts have no entry for (none of its tracks are in the
    // library) is unknown, never 0/0.
    expect(
      await _settle(const AlbumScope(artistId: 1, albumId: 99)),
      const PlaybackAvailability.unknown(offline: true),
    );
    expect(_container.read(albumDownloadCountsProvider(99)).value, isNull);
  });
}

void _syncTests() {
  // The counts follow the catalog, not only downloads.
  test('an album a sync added is known, with its counts', () async {
    expect(
      (await _settle(const AlbumScope(artistId: 1, albumId: 1))).coverage,
      LocalCoverage.downloaded,
    );
    await seedLibrary(_db, const [
      SeedTrack(
        uuid: 'n1',
        title: 'n1',
        artistId: 3,
        artist: 'Cy',
        albumId: 4,
        album: 'Four',
        downloaded: true,
      ),
      SeedTrack(
        uuid: 'n2',
        title: 'n2',
        artistId: 3,
        artist: 'Cy',
        albumId: 4,
        album: 'Four',
        trackNumber: 2,
      ),
    ]);
    await _runSync();
    expect(
      (await _settle(const AlbumScope(artistId: 3, albumId: 4))).coverage,
      LocalCoverage.partial,
    );
    expect(_container.read(albumDownloadCountsProvider(4)).value, (
      downloaded: 1,
      total: 2,
    ));
    expect(
      (await _settle(const ArtistScope(artistId: 3))).coverage,
      LocalCoverage.partial,
    );
    expect(_container.read(artistDownloadCountsProvider(3)).value, (
      downloaded: 1,
      total: 2,
    ));
  });

  test('an album that gains a track is no longer all downloaded', () async {
    const scope = AlbumScope(artistId: 1, albumId: 1);
    const artist = ArtistScope(artistId: 1);
    expect((await _settle(scope)).coverage, LocalCoverage.downloaded);
    await _settle(artist);
    expect(_container.read(artistDownloadCountsProvider(1)).value, (
      downloaded: 2,
      total: 3,
    ));
    await _addTrackToAlbumOne();
    await _runSync();
    expect((await _settle(scope)).coverage, LocalCoverage.partial);
    expect(_container.read(albumDownloadCountsProvider(1)).value, (
      downloaded: 1,
      total: 2,
    ));
    await _settle(artist);
    expect(_container.read(artistDownloadCountsProvider(1)).value, (
      downloaded: 2,
      total: 4,
    ));
  });

  test(
    'a sync that ends while no card is listening is seen on return',
    () async {
      const scope = AlbumScope(artistId: 1, albumId: 1);
      expect((await _settle(scope)).coverage, LocalCoverage.downloaded);
      // The cards are covered (another page is open): their providers pause.
      for (final card in _cards) {
        card.pause();
      }
      await _container.pump();
      final queries = _db.albumCountQueries;
      await _addTrackToAlbumOne();
      await _runSync();
      // Paused: nothing is recomputed while no card listens.
      expect(_db.albumCountQueries, queries);
      for (final card in _cards) {
        card.resume();
      }
      await _container.pump();
      expect(_db.albumCountQueries, queries + 1);
      expect((await _settle(scope)).coverage, LocalCoverage.partial);
    },
  );

  test('one grouped query per finished sync, none per card', () async {
    await _settle(const AlbumScope(artistId: 1, albumId: 1));
    await _settle(const AlbumScope(artistId: 1, albumId: 2));
    final before = _db.albumCountQueries;
    await _runSync();
    await _settle(const AlbumScope(artistId: 1, albumId: 1));
    await _settle(const AlbumScope(artistId: 1, albumId: 2));
    expect(_db.albumCountQueries, before + 1);
  });
}

void _reloadTests() {
  test(
    'while counts reload after a sync, the last known value holds',
    () async {
      const scope = AlbumScope(artistId: 1, albumId: 1);
      expect((await _settle(scope)).coverage, LocalCoverage.downloaded);
      _db.gate = Completer<void>();
      await _addTrackToAlbumOne();
      await _runSync();
      // Previous data while reloading: known and unchanged, never unknown.
      expect(_read(scope).coverage, LocalCoverage.downloaded);
      _db.gate!.complete();
      expect((await _settle(scope)).coverage, LocalCoverage.partial);
    },
  );

  test(
    'while counts reload after a download, the last known value holds',
    () async {
      const scope = AlbumScope(artistId: 2, albumId: 3);
      expect((await _settle(scope)).coverage, LocalCoverage.remote);
      await _settle(const ArtistScope(artistId: 2));
      _db.gate = Completer<void>();
      await markDownloaded(_db, 'd');
      _versions.add(1);
      await _container.read(downloadStatusVersionProvider.future);
      await _container.pump();
      final during = _read(scope);
      // Previous data while reloading: known and unchanged, never a fresh 0/0.
      expect(
        during,
        PlaybackAvailability.of(offline: true, downloaded: 0, total: 1),
      );
      for (final counts in [
        albumDownloadCountsProvider(3),
        artistDownloadCountsProvider(2),
      ]) {
        expect(_container.read(counts).value, (downloaded: 0, total: 1));
      }
      _db.gate!.complete();
      expect((await _settle(scope)).coverage, LocalCoverage.downloaded);
    },
  );
}

void _scopeTests() {
  test('track scopes are computed from the rows', () async {
    final tracks = await BrowseRepository(_db).watchTracks().first;
    final byUuid = {for (final t in tracks) t.uuidId: t};
    expect((await _settle(TrackScope(byUuid['a']!))).canPlay, isTrue);
    expect((await _settle(TrackScope(byUuid['c']!))).canPlay, isFalse);
    final mixed = await _settle(TracksScope([byUuid['a']!, byUuid['c']!]));
    expect(mixed.coverage, LocalCoverage.partial);
    // No count query is needed for rows.
    expect(_db.albumCountQueries + _db.artistCountQueries, 0);
  });

  test('going online re-derives availability', () async {
    const scope = AlbumScope(artistId: 2, albumId: 3);
    expect((await _settle(scope)).canPlay, isFalse);
    _offline.set(false);
    expect((await _settle(scope)).canPlay, isTrue);
  });
}

/// Records the codec of the file of a downloaded track.
Future<void> _keepAs(String uuid, String? codec) =>
    (_db.update(_db.tracks)..where((t) => t.uuidId.equals(uuid))).write(
      TracksCompanion(downloadedCodec: Value(codec)),
    );

void _codecTests() {
  test('offline an album or an artist plays only with a download in a codec '
      'that this device decodes', () async {
    _codecs = const CodecSupport({AudioCodecFamily.aac});
    await markDownloaded(_db, 'c');
    await _keepAs('a', 'alac');
    await _keepAs('b', 'alac');
    await _keepAs('c', 'flac');
    // Album 1 is one file, album 2 two, each in a codec of its own.
    const albumOne = AlbumScope(artistId: 1, albumId: 1);
    const albumTwo = AlbumScope(artistId: 1, albumId: 2);
    const artist = ArtistScope(artistId: 1);
    for (final scope in [albumOne, albumTwo, artist]) {
      final read = await _settle(scope);
      expect((read.canPlay, read.hasAnyDownloaded), (false, true));
    }
    expect(_container.read(albumDownloadCountsProvider(2)).value, (
      downloaded: 2,
      total: 2,
    ));
    _offline.set(false);
    expect((await _settle(albumTwo)).canPlay, isTrue);
    _offline.set(true);

    // One file that plays is enough; a codec that is not known counts as one.
    for (final codec in ['aac', null]) {
      await _keepAs('c', 'flac');
      await _keepAs('b', codec);
      _versions.add(1);
      await _container.read(downloadStatusVersionProvider.future);
      await _container.pump();
      expect((await _settle(albumOne)).canPlay, isFalse, reason: '$codec');
      expect((await _settle(albumTwo)).canPlay, isTrue, reason: '$codec');
      expect((await _settle(artist)).canPlay, isTrue, reason: '$codec');
    }
  });
}
