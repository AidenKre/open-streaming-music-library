import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/download_providers.dart';
import '../helpers/library_seed.dart'
    show SeedTrack, markDownloaded, seedLibrary;
import '../helpers/test_offline.dart';

/// Real in-memory DB whose batched count queries can be held open and are
/// counted, to prove "unknown while loading" and "one grouped query".
class _GatedDb extends AppDatabase {
  _GatedDb() : super(NativeDatabase.memory());

  Completer<void>? gate;
  int albumCountQueries = 0;
  int artistCountQueries = 0;

  @override
  Future<Map<int, ({int total, int downloaded})>>
  getAllAlbumDownloadCounts() async {
    albumCountQueries++;
    await gate?.future;
    return super.getAllAlbumDownloadCounts();
  }

  @override
  Future<Map<int, ({int total, int downloaded})>>
  getAllArtistDownloadCounts() async {
    artistCountQueries++;
    await gate?.future;
    return super.getAllArtistDownloadCounts();
  }
}

/// The sync state, published by the test.
class _SyncStates extends TrackSyncNotifier {
  void publish(TrackSyncState next) => state = AsyncData(next);
}

void main() {
  late _GatedDb db;
  late TestOffline offline;
  late StreamController<int> versions;
  late ProviderContainer container;
  // The cards' subscriptions [settle] opened, so a test can pause them.
  late List<ProviderSubscription<PlaybackAvailability>> cards;

  // Album 1 (artist 1): fully downloaded. Album 2 (artist 1): 1 of 2.
  // Album 3 (artist 2): nothing downloaded.
  const seed = [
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

  setUp(() async {
    db = _GatedDb();
    cards = [];
    await seedLibrary(db, seed);
    offline = TestOffline(true);
    versions = StreamController<int>();
    container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        offlineModeProvider.overrideWith(() => offline),
        downloadStatusVersionProvider.overrideWith((ref) => versions.stream),
        trackSyncProvider.overrideWith(_SyncStates.new),
      ],
    );
    versions.add(0);
  });

  tearDown(() async {
    container.dispose();
    // Not awaited: a never-listened single-subscription controller's close()
    // only completes once someone listens.
    unawaited(versions.close());
    await db.close();
  });

  PlaybackAvailability read(LibraryScope scope) =>
      container.read(playbackAvailabilityProvider(scope));

  /// Keeps the auto-dispose family element alive and lets it settle.
  Future<PlaybackAvailability> settle(LibraryScope scope) async {
    cards.add(container.listen(playbackAvailabilityProvider(scope), (_, _) {}));
    final counts = switch (scope) {
      AlbumScope(:final albumId) => albumDownloadCountsProvider(albumId),
      ArtistScope(:final artistId) => artistDownloadCountsProvider(artistId),
      _ => null,
    };
    if (counts != null) {
      final ready = Completer<void>();
      final sub = container.listen(counts, (_, next) {
        if (ready.isCompleted || next.isLoading) return;
        if (next.hasError) {
          ready.completeError(next.error!, next.stackTrace);
        } else {
          ready.complete();
        }
      }, fireImmediately: true);
      try {
        await ready.future.timeout(const Duration(seconds: 5));
      } finally {
        sub.close();
      }
    }
    await container.pump();
    return read(scope);
  }

  test('unknown while the batched counts load, never zero', () async {
    db.gate = Completer<void>();
    const album = AlbumScope(artistId: 1, albumId: 1);
    container.listen(playbackAvailabilityProvider(album), (_, _) {});
    expect(read(album), const PlaybackAvailability.unknown(offline: true));
    expect(read(album).canPlay, isFalse);
    db.gate!.complete();
    expect(
      await settle(album),
      PlaybackAvailability.of(offline: true, downloaded: 1, total: 1),
    );
  });

  test('album and artist scopes come from the batched counts', () async {
    expect(
      (await settle(const AlbumScope(artistId: 1, albumId: 1))).coverage,
      LocalCoverage.downloaded,
    );
    final afterFirstCard = db.albumCountQueries;
    expect(
      (await settle(const AlbumScope(artistId: 1, albumId: 2))).coverage,
      LocalCoverage.partial,
    );
    expect(
      (await settle(const AlbumScope(artistId: 2, albumId: 3))).coverage,
      LocalCoverage.remote,
    );
    expect(
      (await settle(const ArtistScope(artistId: 1))).coverage,
      LocalCoverage.partial,
    );
    final afterFirstArtist = db.artistCountQueries;
    expect(
      (await settle(const ArtistScope(artistId: 2))).coverage,
      LocalCoverage.remote,
    );
    // More cards never mean more queries: one grouped read serves them all.
    expect(db.albumCountQueries, afterFirstCard);
    expect(db.artistCountQueries, afterFirstArtist);
  });

  /// A sync (or single-track refresh) starts and ends; the download counter
  /// does not move.
  Future<void> runSync() async {
    await container.read(trackSyncProvider.future);
    final sync = container.read(trackSyncProvider.notifier) as _SyncStates;
    sync.publish(const TrackSyncState(isSyncing: true));
    await container.pump();
    sync.publish(const TrackSyncState());
    await container.pump();
  }

  // The counts follow the catalog, not only downloads.
  test('an album a sync added is known, with its counts', () async {
    expect(
      (await settle(const AlbumScope(artistId: 1, albumId: 1))).coverage,
      LocalCoverage.downloaded,
    );
    await seedLibrary(db, const [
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
    await runSync();
    expect(
      (await settle(const AlbumScope(artistId: 3, albumId: 4))).coverage,
      LocalCoverage.partial,
    );
    expect(container.read(albumDownloadCountsProvider(4)).value, (
      downloaded: 1,
      total: 2,
    ));
    expect(
      (await settle(const ArtistScope(artistId: 3))).coverage,
      LocalCoverage.partial,
    );
    expect(container.read(artistDownloadCountsProvider(3)).value, (
      downloaded: 1,
      total: 2,
    ));
  });

  /// Album 1 (artist 1) gains a track that is not downloaded.
  Future<void> addTrackToAlbumOne() => seedLibrary(db, const [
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

  test('an album that gains a track is no longer all downloaded', () async {
    const scope = AlbumScope(artistId: 1, albumId: 1);
    const artist = ArtistScope(artistId: 1);
    expect((await settle(scope)).coverage, LocalCoverage.downloaded);
    await settle(artist);
    expect(container.read(artistDownloadCountsProvider(1)).value, (
      downloaded: 2,
      total: 3,
    ));
    await addTrackToAlbumOne();
    await runSync();
    expect((await settle(scope)).coverage, LocalCoverage.partial);
    expect(container.read(albumDownloadCountsProvider(1)).value, (
      downloaded: 1,
      total: 2,
    ));
    await settle(artist);
    expect(container.read(artistDownloadCountsProvider(1)).value, (
      downloaded: 2,
      total: 4,
    ));
  });

  test(
    'a sync that ends while no card is listening is seen on return',
    () async {
      const scope = AlbumScope(artistId: 1, albumId: 1);
      expect((await settle(scope)).coverage, LocalCoverage.downloaded);
      // The cards are covered (another page is open): their providers pause.
      for (final card in cards) {
        card.pause();
      }
      await container.pump();
      final queries = db.albumCountQueries;
      await addTrackToAlbumOne();
      await runSync();
      // Paused: nothing is recomputed while no card listens.
      expect(db.albumCountQueries, queries);
      for (final card in cards) {
        card.resume();
      }
      await container.pump();
      expect(db.albumCountQueries, queries + 1);
      expect((await settle(scope)).coverage, LocalCoverage.partial);
    },
  );

  test(
    'while counts reload after a sync, the last known value holds',
    () async {
      const scope = AlbumScope(artistId: 1, albumId: 1);
      expect((await settle(scope)).coverage, LocalCoverage.downloaded);
      db.gate = Completer<void>();
      await addTrackToAlbumOne();
      await runSync();
      // Previous data while reloading: known and unchanged, never unknown.
      expect(read(scope).coverage, LocalCoverage.downloaded);
      db.gate!.complete();
      expect((await settle(scope)).coverage, LocalCoverage.partial);
    },
  );

  test('one grouped query per finished sync, none per card', () async {
    await settle(const AlbumScope(artistId: 1, albumId: 1));
    await settle(const AlbumScope(artistId: 1, albumId: 2));
    final before = db.albumCountQueries;
    await runSync();
    await settle(const AlbumScope(artistId: 1, albumId: 1));
    await settle(const AlbumScope(artistId: 1, albumId: 2));
    expect(db.albumCountQueries, before + 1);
  });

  test('an album missing from the counts map is unknown, not 0/0', () async {
    // An album the counts have no entry for (none of its tracks are in the
    // library) is unknown, never 0/0.
    expect(
      await settle(const AlbumScope(artistId: 1, albumId: 99)),
      const PlaybackAvailability.unknown(offline: true),
    );
    expect(container.read(albumDownloadCountsProvider(99)).value, isNull);
  });

  test('track scopes are computed from the rows', () async {
    final tracks = await BrowseRepository(db).watchTracks().first;
    final byUuid = {for (final t in tracks) t.uuidId: t};
    expect((await settle(TrackScope(byUuid['a']!))).canPlay, isTrue);
    expect((await settle(TrackScope(byUuid['c']!))).canPlay, isFalse);
    final mixed = await settle(TracksScope([byUuid['a']!, byUuid['c']!]));
    expect(mixed.coverage, LocalCoverage.partial);
    // No count query is needed for rows.
    expect(db.albumCountQueries + db.artistCountQueries, 0);
  });

  test('going online re-derives availability', () async {
    const scope = AlbumScope(artistId: 2, albumId: 3);
    expect((await settle(scope)).canPlay, isFalse);
    offline.set(false);
    expect((await settle(scope)).canPlay, isTrue);
  });

  test(
    'while counts reload after a download, the last known value holds',
    () async {
      const scope = AlbumScope(artistId: 2, albumId: 3);
      expect((await settle(scope)).coverage, LocalCoverage.remote);
      db.gate = Completer<void>();
      await markDownloaded(db, 'd');
      versions.add(1);
      await container.read(downloadStatusVersionProvider.future);
      await container.pump();
      final during = read(scope);
      // Previous data while reloading: known and unchanged, never a fresh 0/0.
      expect(
        during,
        PlaybackAvailability.of(offline: true, downloaded: 0, total: 1),
      );
      db.gate!.complete();
      expect((await settle(scope)).coverage, LocalCoverage.downloaded);
    },
  );
}
