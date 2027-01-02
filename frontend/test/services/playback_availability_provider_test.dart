import 'dart:async';
import 'dart:math';

import 'package:drift/drift.dart' show ApplyInterceptor, Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/database/statement_ids.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/download_providers.dart';
import '../helpers/library_seed.dart'
    show SeedTrack, markDownloaded, seedLibrary;
import '../helpers/query_probes.dart';
import '../helpers/run_async_until.dart';
import '../helpers/test_database.dart';
import '../helpers/test_offline.dart';

/// Real in-memory DB whose counts can be held open and are kept by the id they
/// are of.
class _GatedDb extends AppDatabase {
  _GatedDb() : super(memoryExecutor().interceptWith(_statements));

  Completer<void>? gate;
  final countedAlbums = <int>[];
  final countedArtists = <int>[];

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
  Future<Map<int, DownloadCounts>> albumDownloadCounts(Set<int> albumIds) {
    countedAlbums.addAll(albumIds);
    return _held(() => super.albumDownloadCounts(albumIds));
  }

  @override
  Future<Map<int, DownloadCounts>> artistDownloadCounts(Set<int> artistIds) {
    countedArtists.addAll(artistIds);
    return _held(() => super.artistDownloadCounts(artistIds));
  }
}

/// The sync state, published by the test.
class _SyncStates extends TrackSyncNotifier {
  void publish(TrackSyncState next) => state = AsyncData(next);
}

late SelectRecorder _statements;
late _GatedDb _db;
late CodecSupport _codecs;
late TestOffline _offline;
late StreamController<int> _versions;
late int _version;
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
    _statements = SelectRecorder(capture: true);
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
    _versions.add(_version = 0);
  });

  tearDown(() async {
    _container.dispose();
    // Not awaited: a never-listened single-subscription controller's close()
    // only completes once someone listens.
    unawaited(_versions.close());
    await _db.close();
  });

  _countTests();
  _shownTests();
  _manyShownTests();
  _syncTests();
  _reloadTests();
  _scopeTests();
  _codecTests();
}

PlaybackAvailability _read(ItemScope scope) =>
    _container.read(playbackAvailabilityProvider(scope));

/// The counts that are asked for in one turn are read at its end.
Future<void> _startCounts() async {
  await _container.pump();
  await pumpEventQueue(times: 1);
}

/// The download counter of the app goes up, and what follows from it is read.
Future<void> _finishDownload() async {
  // Nothing else may be shown, and what nothing listens to stands still.
  final counter = _container.listen(downloadStatusVersionProvider, (_, _) {});
  _versions.add(++_version);
  await turnsUntil(
    () => _container.read(downloadStatusVersionProvider).value == _version,
    reason: 'the counter',
  );
  counter.close();
  await _startCounts();
  await turnsUntil(() => _db.countsUnderWay == 0, reason: 'the counts');
  await _container.pump();
}

/// Keeps the auto-dispose family element alive and lets it settle.
Future<PlaybackAvailability> _settle(ItemScope scope) async {
  _cards.add(_container.listen(playbackAvailabilityProvider(scope), (_, _) {}));
  final counts = switch (scope) {
    AlbumScope(:final albumId) => albumDownloadCountsProvider(albumId),
    ArtistScope(:final artistId) => artistDownloadCountsProvider(artistId),
    TrackScope() => null,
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
  await _startCounts();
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

void _countTests() {
  test('unknown while the counts of a card load, never zero', () async {
    _db.gate = Completer<void>();
    const album = AlbumScope(artistId: 1, albumId: 1);
    _container.listen(playbackAvailabilityProvider(album), (_, _) {});
    _container.listen(albumDownloadCountsProvider(1), (_, _) {});
    expect(_read(album), const PlaybackAvailability.unknown(offline: true));
    expect(_read(album).canPlay, isFalse);
    expect(_container.read(albumDownloadCountsProvider(1)).hasValue, isFalse);
    _db.gate!.complete();
    expect(
      await _settle(album),
      PlaybackAvailability.of(offline: true, downloaded: 1, total: 1),
    );
  });

  test('an album or artist is counted once for its counts and for whether it '
      'can play', () async {
    for (final (scope, coverage) in const [
      (AlbumScope(artistId: 1, albumId: 1), LocalCoverage.downloaded),
      (AlbumScope(artistId: 1, albumId: 2), LocalCoverage.partial),
      (AlbumScope(artistId: 2, albumId: 3), LocalCoverage.remote),
      (ArtistScope(artistId: 1), LocalCoverage.partial),
      (ArtistScope(artistId: 2), LocalCoverage.remote),
    ]) {
      expect((await _settle(scope)).coverage, coverage, reason: '$scope');
    }
    for (final id in [1, 2, 3]) {
      _container.listen(albumDownloadCountsProvider(id), (_, _) {});
    }
    for (final id in [1, 2]) {
      _container.listen(artistDownloadCountsProvider(id), (_, _) {});
    }
    _db.countedAlbums.clear();
    _db.countedArtists.clear();
    await _finishDownload();
    expect(_db.countedAlbums, unorderedEquals([1, 2, 3]));
    expect(_db.countedArtists, unorderedEquals([1, 2]));
  });

  test('9 tracks with 4 downloads read as 4 of 9, and an album or artist '
      'without tracks as unknown', () async {
    await seedLibrary(_db, [
      for (var n = 1; n <= 9; n++)
        SeedTrack(
          uuid: 'nine-$n',
          title: 'n',
          artistId: 9,
          artist: 'Di',
          albumId: 90,
          album: 'Nine',
          trackNumber: n,
          downloaded: n <= 4,
        ),
    ]);
    // Two codecs, and one that is not known.
    await _keepAs('nine-1', 'flac');
    await _keepAs('nine-2', 'flac');
    await _keepAs('nine-3', 'aac');
    await _settle(const AlbumScope(artistId: 9, albumId: 90));
    await _settle(const ArtistScope(artistId: 9));
    expect(_container.read(albumDownloadCountsProvider(90)).value, (
      downloaded: 4,
      total: 9,
    ));
    expect(_container.read(artistDownloadCountsProvider(9)).value, (
      downloaded: 4,
      total: 9,
    ));

    for (final (scope, counts) in [
      (
        const AlbumScope(artistId: 1, albumId: 99),
        albumDownloadCountsProvider(99),
      ),
      (const ArtistScope(artistId: 99), artistDownloadCountsProvider(99)),
    ]) {
      expect(
        await _settle(scope),
        const PlaybackAvailability.unknown(offline: true),
      );
      final read = _container.read(counts);
      expect((read.hasValue, read.value), (true, null));
    }
  });
}

void _shownTests() {
  test('a finished download counts the album that is shown, through an index, '
      'and no other', () async {
    await _settle(const AlbumScope(artistId: 1, albumId: 2));
    _statements.reset();
    await markDownloaded(_db, 'c');
    await _finishDownload();

    final count = _statements.statements.single;
    expect(count.args, [2]);
    final steps = await _db.planTextsOf(count);
    expect(steps, contains(contains('(album_id=?)')));
    expect(steps, isNot(contains(startsWith('SCAN'))));
    expect(_container.read(albumDownloadCountsProvider(2)).value, (
      downloaded: 2,
      total: 2,
    ));
  });

  test('an album that is closed is not counted by the next download, one that '
      'is open is counted by the next sync', () async {
    await _settle(const AlbumScope(artistId: 1, albumId: 1));
    await _settle(const AlbumScope(artistId: 2, albumId: 3));
    _cards.first.close();
    await _container.pump();
    _db.countedAlbums.clear();
    await _runSync();
    expect(_db.countedAlbums, [3]);

    _cards.last.close();
    await _container.pump();
    _statements.reset();
    await _finishDownload();
    expect(_statements.statements, isEmpty);
  });

  test('through many downloads, syncs, openings and closings each open album '
      'has its counts and is counted once a time', () async {
    final random = Random(7);
    final counts = {1: (1, 1), 2: (1, 2), 3: (0, 1)};
    final open = <int, ProviderSubscription<Object?>>{};
    for (var step = 0; step < 80; step++) {
      final album = 1 + random.nextInt(3);
      if (random.nextBool()) {
        await _openOrClose(open, album);
        continue;
      }
      final isDownloaded = random.nextBool();
      final (downloaded, total) = counts[album]!;
      counts[album] = (downloaded + (isDownloaded ? 1 : 0), total + 1);
      _db.countedAlbums.clear();
      await _addTrack(album, 'step-$step', isDownloaded: isDownloaded);
      expect(_db.countedAlbums, unorderedEquals(open.keys), reason: '$step');
      expect(
        {for (final id in open.keys) id: _shownCounts(id)},
        {for (final id in open.keys) id: counts[id]},
        reason: '$step',
      );
    }
  });
}

void _manyShownTests() {
  test('a finished download, and a finished sync, runs as many statements with '
      '200 albums and artists shown as with 20', () async {
    await seedLibrary(_db, [
      for (var id = 101; id <= 300; id++)
        SeedTrack(
          uuid: 'many-$id',
          title: 'm',
          artistId: id,
          artist: 'Artist $id',
          albumId: id,
          album: 'Album $id',
        ),
    ]);
    Future<void> show(int from, int to) async {
      for (var id = from; id <= to; id++) {
        _container.listen(albumDownloadCountsProvider(id), (_, _) {});
        _container.listen(artistDownloadCountsProvider(id), (_, _) {});
      }
      await turnsUntil(
        () => _container.read(albumDownloadCountsProvider(to)).hasValue,
        reason: 'the counts',
      );
      await _container.pump();
    }

    Future<(int, int)> statements() async {
      _statements.reset();
      await _finishDownload();
      final afterDownload = _statements.selects;
      await _runSync();
      await turnsUntil(() => _db.countsUnderWay == 0, reason: 'the counts');
      return (afterDownload, _statements.selects - afterDownload);
    }

    await show(101, 120);
    // One for the albums and one for the artists.
    expect(await statements(), (2, 2));
    await show(121, 300);
    expect(await statements(), (2, 2));

    await markDownloaded(_db, 'many-250');
    await _finishDownload();
    expect(_shownCounts(250), (1, 1));
    expect(_shownCounts(251), (0, 1));
  });

  test('more albums than one statement takes are all counted', () async {
    final counts = await _db.albumDownloadCounts({
      1,
      for (var id = 0; id < idsPerStatement; id++) 1000 + id,
      3,
    });
    expect(
      {for (final MapEntry(:key, :value) in counts.entries) key: value.total},
      {1: 1, 3: 1},
    );
  });

  test('of two open albums the one that is closed is not counted by the next '
      'download, and the other is', () async {
    await _settle(const AlbumScope(artistId: 1, albumId: 1));
    await _settle(const AlbumScope(artistId: 1, albumId: 2));
    _cards.first.close();
    await _container.pump();
    _db.countedAlbums.clear();
    await markDownloaded(_db, 'c');
    await _finishDownload();
    expect(_db.countedAlbums, [2]);
    expect(_shownCounts(2), (2, 2));
  });

  test('how many tracks an album has is read again after a sync, and not after '
      'a download', () async {
    final total = _container.listen(albumTrackTotalProvider(1), (_, _) {});
    await turnsUntil(() => total.read().value == 1, reason: 'the total');
    _db.countedAlbums.clear();
    await _finishDownload();
    expect(_db.countedAlbums, isEmpty);

    await _addTrackToAlbumOne();
    await _runSync();
    await turnsUntil(() => total.read().value == 2, reason: 'the new total');
    expect(_db.countedAlbums, [1]);
  });
}

(int, int) _shownCounts(int album) {
  final shown = _container.read(albumDownloadCountsProvider(album)).value!;
  return (shown.downloaded, shown.total);
}

Future<void> _openOrClose(
  Map<int, ProviderSubscription<Object?>> open,
  int album,
) async {
  if (open.remove(album) case final shown?) {
    shown.close();
  } else {
    final counts = albumDownloadCountsProvider(album);
    open[album] = _container.listen(counts, (_, _) {});
    await turnsUntil(
      () => _db.countsUnderWay == 0 && _container.read(counts).hasValue,
      reason: 'album $album',
    );
  }
  await _container.pump();
}

/// Album [album] gains the track [uuid], by a download or by a sync.
Future<void> _addTrack(
  int album,
  String uuid, {
  required bool isDownloaded,
}) async {
  await seedLibrary(_db, [
    SeedTrack(
      uuid: uuid,
      title: uuid,
      artistId: album == 3 ? 2 : 1,
      artist: 'Any',
      albumId: album,
      album: 'Any',
      downloaded: isDownloaded,
    ),
  ]);
  if (isDownloaded) return _finishDownload();
  await _runSync();
  await turnsUntil(() => _db.countsUnderWay == 0, reason: 'the counts');
  await _container.pump();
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
      _db.countedAlbums.clear();
      await _addTrackToAlbumOne();
      await _runSync();
      // Paused: nothing is recomputed while no card listens.
      expect(_db.countedAlbums, isEmpty);
      for (final card in _cards) {
        card.resume();
      }
      await _container.pump();
      expect(_db.countedAlbums, [1]);
      expect((await _settle(scope)).coverage, LocalCoverage.partial);
    },
  );

  test('a finished sync counts each album that is shown once', () async {
    await _settle(const AlbumScope(artistId: 1, albumId: 1));
    await _settle(const AlbumScope(artistId: 1, albumId: 2));
    _db.countedAlbums.clear();
    await _runSync();
    await _settle(const AlbumScope(artistId: 1, albumId: 1));
    await _settle(const AlbumScope(artistId: 1, albumId: 2));
    expect(_db.countedAlbums, unorderedEquals([1, 2]));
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
    final mixed = _container.read(codecSupportProvider).availabilityOf([
      byUuid['a']!,
      byUuid['c']!,
    ], offline: true);
    expect(mixed.coverage, LocalCoverage.partial);
    // No count query is needed for rows.
    expect([..._db.countedAlbums, ..._db.countedArtists], isEmpty);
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
      await _finishDownload();
      expect((await _settle(albumOne)).canPlay, isFalse, reason: '$codec');
      expect((await _settle(albumTwo)).canPlay, isTrue, reason: '$codec');
      expect((await _settle(artist)).canPlay, isTrue, reason: '$codec');
    }
  });
}
