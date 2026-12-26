import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/history_intent.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/local_cover_art_store.dart';
import 'package:frontend/services/settings_service.dart';

import '../helpers/library_seed.dart'
    show SeedTrack, markDownloaded, seedLibrary;
import '../helpers/no_server_api.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';
import '../helpers/test_offline.dart';
import '../ui/browse_harness.dart';

/// Records the manager calls instead of downloading.
class RecordingDownloads extends DownloadManager {
  RecordingDownloads(AppDatabase db, LocalCoverArtStore store, Directory dir)
    : super(
        db: db,
        coverArtStore: store,
        directoryProvider: () async => dir,
        apiClient: noServerApi(),
      );

  /// `kind:uuid,uuid:quality` (records holding lists aren't deep-equal).
  final calls = <String>[];

  @override
  Future<DownloadResult> enqueueTracks(
    List<TrackUI> tracks, {
    required String quality,
  }) async {
    calls.add('enqueue:${tracks.map((t) => t.uuidId).join(',')}:$quality');
    return (queued: 1, underWay: 1);
  }

  @override
  Future<DownloadResult> enqueueTracksAtQuality(
    List<TrackUI> tracks, {
    required String quality,
    bool force = false,
  }) async {
    calls.add('atQuality:${tracks.map((t) => t.uuidId).join(',')}:$quality');
    return (queued: 3, underWay: 0);
  }

  @override
  Future<void> deleteDownloadsForUuids(Iterable<String> uuids) async =>
      calls.add('delete:${uuids.join(',')}');
}

/// The real repository, recording what connectivity the controller passed.
class SpyRepository extends BrowseRepository {
  SpyRepository(super.db);
  final offlineArgs = <bool>[];
  Completer<List<TrackUI>>? pendingMembers;

  @override
  Future<List<TrackUI>> getTracksForScope(
    LibraryScope scope, {
    required bool offline,
  }) {
    offlineArgs.add(offline);
    if (pendingMembers != null) return pendingMembers!.future;
    return super.getTracksForScope(scope, offline: offline);
  }
}

late AppDatabase db;
late Directory dir;
late RecordingDownloads downloads;
late SpyRepository repo;
late RecordingAudio audio;
late TestOffline offline;
late ProviderContainer container;
bool containerDisposed = false;

// The mid-request cases end the scope themselves; the cleanup runs this
// again, so it must be safe to call twice.
void disposeContainer() {
  if (containerDisposed) return;
  containerDisposed = true;
  container.dispose();
}

// Album 2 (2010) is first in artist 1's grid; its tracks are inserted out
// of order.
const seed = [
  SeedTrack(
    uuid: 'a1',
    title: 'a1',
    artistId: 1,
    artist: 'Ann',
    albumId: 1,
    album: 'Old',
    albumYear: 2001,
  ),
  SeedTrack(
    uuid: 'n2',
    title: 'n2',
    artistId: 1,
    artist: 'Ann',
    albumId: 2,
    album: 'New',
    albumYear: 2010,
    trackNumber: 2,
  ),
  SeedTrack(
    uuid: 'n1',
    title: 'n1',
    artistId: 1,
    artist: 'Ann',
    albumId: 2,
    album: 'New',
    albumYear: 2010,
    trackNumber: 1,
  ),
];

LibraryActionControls actions() => container.read(libraryActionsProvider);

Future<Map<String, TrackUI>> tracksByUuid() async => {
  for (final t in await repo.watchTracks().first) t.uuidId: t,
};

void main() {
  setUp(() async {
    db = testDatabase();
    containerDisposed = false;
    await seedLibrary(db, seed);
    dir = await Directory.systemTemp.createTemp('library-actions');
    final store = await LocalCoverArtStore.create(
      directoryProvider: () async => dir,
      apiClient: noServerApi(),
    );
    downloads = RecordingDownloads(db, store, dir);
    repo = SpyRepository(db);
    audio = RecordingAudio();
    offline = TestOffline(false);
    container = testContainer(
      db: db,
      disposeAtEnd: false,
      overrides: [
        browseRepositoryProvider.overrideWithValue(repo),
        downloadManagerProvider.overrideWithValue(downloads),
        queuePlayerProvider.overrideWith(() => audio),
        playbackRequestsProvider.overrideWith(
          (ref) => RecordingRequests(ref, audio),
        ),
        offlineModeProvider.overrideWith(() => offline),
        downloadQualityProvider.overrideWithValue('320'),
      ],
    );
    addTearDown(disposeContainer);
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  _endedSessionTests();
  _collectionQueueTests();
  _rowTapTests();
  _playAndShuffleTests();
  _outcomeTests();
}

void _endedSessionTests() {
  for (final (label, command)
      in <(String, Future<void> Function(LibraryActionControls))>[
        ('Play Next', (a) => a.playNext(const ArtistScope(artistId: 1))),
        ('Add to Queue', (a) => a.addToQueue(const ArtistScope(artistId: 1))),
        ('Download', (a) => a.download(const ArtistScope(artistId: 1))),
        (
          'Download at quality',
          (a) => a.downloadAtQuality(const ArtistScope(artistId: 1), '128'),
        ),
        (
          'Delete downloads',
          (a) => a.deleteDownloads(const ArtistScope(artistId: 1)),
        ),
      ]) {
    test(
      '$label stops if its session ends during the membership read',
      () async {
        final tracks = await tracksByUuid();
        repo.pendingMembers = Completer<List<TrackUI>>();
        final pending = command(actions());
        expect(repo.offlineArgs, [false], reason: 'membership is in flight');
        disposeContainer();
        final completion = expectLater(pending, completes);
        repo.pendingMembers!.complete(tracks.values.toList());
        await completion;
        expect(audio.calls, isEmpty);
        expect(downloads.calls, isEmpty);
      },
    );
  }
}

void _collectionQueueTests() {
  test('Play next on an album queues its tracks in album order', () async {
    await actions().playNext(const AlbumScope(artistId: 1, albumId: 2));
    expect(audio.calls, [
      {
        'method': 'playNext',
        'uuids': ['n1', 'n2'],
      },
    ]);
  });

  test(
    'Add to queue on an artist follows the grid, then album order',
    () async {
      await actions().addToQueue(const ArtistScope(artistId: 1));
      expect(audio.calls, [
        {
          'method': 'addToQueue',
          'uuids': ['a1', 'n1', 'n2'],
        },
      ]);
    },
  );

  test('a download of what has no track asks for none and says so', () async {
    const gone = AlbumScope(artistId: 1, albumId: 99);
    expect(await actions().download(gone), isNull);
    expect(await actions().downloadAtQuality(gone, '128'), isNull);
    expect(downloads.calls, isEmpty);
  });

  test('a scope with no members submits nothing', () async {
    await actions().playNext(const AlbumScope(artistId: 1, albumId: 99));
    await actions().addToQueue(const ArtistScope(artistId: 42));
    expect(audio.calls, isEmpty);
  });

  test(
    'the controller passes the observed offline state to the model',
    () async {
      await markDownloaded(db, 'n2');
      container.read(offlineModeProvider);
      offline.set(true);
      await actions().playNext(const AlbumScope(artistId: 1, albumId: 2));
      offline.set(false);
      await actions().download(const AlbumScope(artistId: 1, albumId: 2));
      expect(repo.offlineArgs, [true, false]);
    },
  );

  test('offline, Play next on an album queues only its downloads', () async {
    await markDownloaded(db, 'n2');
    container.read(offlineModeProvider);
    offline.set(true);
    await actions().playNext(const AlbumScope(artistId: 1, albumId: 2));
    await actions().addToQueue(const ArtistScope(artistId: 1));
    expect(audio.calls, [
      {
        'method': 'playNext',
        'uuids': ['n2'],
      },
      {
        'method': 'addToQueue',
        'uuids': ['n2'],
      },
    ]);
  });

  // A guard for the offline narrowing above: Delete must still reach every
  // member's file (a damaged download included) and fence every member's
  // queued download, and Download every missing member.
  test('offline, Download and Delete act on the whole collection', () async {
    await markDownloaded(db, 'n1');
    await (db.update(db.tracks)..where((t) => t.uuidId.equals('n2'))).write(
      const TracksCompanion(
        filePath: Value('/downloads/n2.flac'),
        damagedFilePath: Value('/downloads/n2.bad'),
      ),
    );
    container.read(offlineModeProvider);
    offline.set(true);
    await actions().deleteDownloads(const ArtistScope(artistId: 1));
    await actions().download(const AlbumScope(artistId: 1, albumId: 2));
    await actions().downloadAtQuality(const ArtistScope(artistId: 1), '128');
    expect(downloads.calls, [
      'delete:a1,n1,n2',
      'enqueue:n1,n2:320',
      'atQuality:a1,n1,n2:128',
    ]);
  });

  test(
    'Play from a list starts the explicit list at the chosen track',
    () async {
      final t = await tracksByUuid();
      await actions().playFromList(
        [t['n2']!, t['a1']!, t['n1']!],
        1,
        source: 'search',
      );
      expect(audio.calls, [
        {
          'method': 'playFromTrackList',
          'uuids': ['n2', 'a1', 'n1'],
          'uuid': 'a1',
          'sourceType': 'search',
        },
      ]);
    },
  );
}

void _rowTapTests() {
  test('a row tap in an album queues the album in its order', () async {
    final t = await tracksByUuid();
    await actions().playFrom(
      ListQuery.album(const AlbumScope(artistId: 1, albumId: 2)),
      t['n2']!,
    );
    expect(audio.calls, [
      {
        'method': 'playFromTrackList',
        'uuids': ['n1', 'n2'],
        'uuid': 'n2',
        'sourceType': 'album',
      },
    ]);
  });

  test('a row tap in the library queues the library list, filter '
      'kept', () async {
    final t = await tracksByUuid();
    await markDownloaded(db, 'a1');
    await markDownloaded(db, 'n2');
    await actions().playFrom(
      ListQuery(
        kind: MediaKind.tracks,
        sort: LibrarySort.album,
        filter: LibraryFilter.downloaded,
      ),
      t['a1']!,
    );
    final call = audio.calls.single;
    expect(call['sourceType'], 'library');
    expect(call['uuids'], unorderedEquals(['a1', 'n2']));
    expect(call['uuid'], 'a1');
  });

  test(
    'Download uses the default quality; Download at quality overrides it',
    () async {
      expect(
        await actions().download(const AlbumScope(artistId: 1, albumId: 2)),
        (queued: 1, underWay: 1),
      );
      expect(
        await actions().downloadAtQuality(
          const ArtistScope(artistId: 1),
          '128',
        ),
        (queued: 3, underWay: 0),
      );
      expect(downloads.calls, ['enqueue:n1,n2:320', 'atQuality:a1,n1,n2:128']);
    },
  );

  test(
    'Delete downloads deletes every member, a single track included',
    () async {
      final t = await tracksByUuid();
      await actions().deleteDownloads(
        const AlbumScope(artistId: 1, albumId: 2),
      );
      await actions().deleteDownloads(TrackScope(t['a1']!));
      await actions().deleteDownloads(
        const AlbumScope(artistId: 1, albumId: 99),
      );
      expect(downloads.calls, ['delete:n1,n2', 'delete:a1']);
    },
  );

  test(
    'Play from a list ignores an empty list or an out-of-range start',
    () async {
      final t = await tracksByUuid();
      await actions().playFromList(const [], 0, source: 'search');
      await actions().playFromList([t['a1']!], 1, source: 'search');
      await actions().playFromList([t['a1']!], -1, source: 'search');
      expect(audio.calls, isEmpty);
    },
  );

  test(
    'Play next on a compilation queues track order, not artist order',
    () async {
      await seedLibrary(db, const [
        // Artist, title and uuid orders all disagree with track numbers.
        SeedTrack(
          uuid: 'c-a',
          title: 'Aa',
          artistId: 9,
          artist: 'Amy',
          albumId: 5,
          album: 'Hits',
          trackNumber: 2,
        ),
        SeedTrack(
          uuid: 'c-z',
          title: 'Zz',
          artistId: 9,
          artist: 'Zed',
          albumId: 5,
          album: 'Hits',
          trackNumber: 1,
        ),
      ]);
      await actions().playNext(const AlbumScope(artistId: 9, albumId: 5));
      expect(audio.calls, [
        {
          'method': 'playNext',
          'uuids': ['c-z', 'c-a'],
        },
      ]);
    },
  );
}

void _playAndShuffleTests() {
  group('collection Play and Shuffle', () {
    const album = AlbumScope(artistId: 1, albumId: 2);
    const artist = ArtistScope(artistId: 1);

    test('Play submits the album in album order, canonically', () async {
      expect(await actions().play(album), isA<Accepted>());
      expect(audio.calls, [
        {
          'method': 'playCollection',
          'collection': album,
          'uuids': ['n1', 'n2'],
          'shuffle': ShuffleStart.canonical,
        },
      ]);
    });

    test(
      'Shuffle submits the artist in grid order, from a random start',
      () async {
        expect(await actions().shuffle(artist), isA<Accepted>());
        expect(audio.calls, [
          {
            'method': 'playCollection',
            'collection': artist,
            'uuids': ['a1', 'n1', 'n2'],
            'shuffle': ShuffleStart.random,
          },
        ]);
      },
    );

    test(
      'offline, Play and Shuffle submit only the downloaded members',
      () async {
        await markDownloaded(db, 'a1');
        await markDownloaded(db, 'n2');
        container.read(offlineModeProvider);
        offline.set(true);
        await actions().play(artist);
        await actions().shuffle(album);
        expect(repo.offlineArgs, [true, true]);
        expect(
          [for (final c in audio.calls) c['uuids']],
          [
            ['a1', 'n2'],
            ['n2'],
          ],
        );
      },
    );

    test('a collection with no members submits nothing', () async {
      expect(
        await actions().play(const AlbumScope(artistId: 1, albumId: 99)),
        isA<RejectedEmpty>(),
      );
      expect(
        await actions().shuffle(const ArtistScope(artistId: 42)),
        isA<RejectedEmpty>(),
      );
      expect(audio.calls, isEmpty);
    });

    test('offline with nothing downloaded, Play submits nothing', () async {
      container.read(offlineModeProvider);
      offline.set(true);
      expect(await actions().play(album), isA<RejectedUnplayableOffline>());
      expect(audio.calls, isEmpty);
    });

    test('Play and Shuffle carry no click before readiness', () async {
      await seedTestBinding(db, instanceId: 'srv-1'); // not reconciled
      await actions().play(album);
      await actions().shuffle(artist);
      expect(audio.intents, [null, null]);
    });

    test('under readiness, Play and Shuffle carry one collection intent '
        '(never a member track)', () async {
      await seedTestBinding(db, instanceId: 'srv-1', reconciled: true);
      await actions().play(album);
      await actions().shuffle(artist);
      expect(
        [for (final it in audio.intents) (it?.entityType, it?.entityRef)],
        [('album', 'srv-1:2'), ('artist', 'srv-1:1')],
      );
    });

    for (final (label, command)
        in <(String, Future<PlaybackOutcome> Function(LibraryActionControls))>[
          ('Play', (a) => a.play(album)),
          ('Shuffle', (a) => a.shuffle(artist)),
        ]) {
      test(
        '$label stops if its session ends during the membership read',
        () async {
          final tracks = await tracksByUuid();
          repo.pendingMembers = Completer<List<TrackUI>>();
          final pending = command(actions());
          disposeContainer();
          final completion = expectLater(pending, completes);
          repo.pendingMembers!.complete(tracks.values.toList());
          await completion;
          expect(audio.calls, isEmpty);
        },
      );
    }
  });
}

void _outcomeTests() {
  group('accepted intents and outcomes', () {
    Future<TrackUI> trackOf(String uuid) async => (await repo.getTracksForScope(
      const ArtistScope(artistId: 1),
      offline: false,
    )).firstWhere((t) => t.uuidId == uuid);

    test('a one-track scope carries a track click intent', () async {
      final track = await trackOf('n1');
      await container.read(libraryActionsProvider).playNext(TrackScope(track));
      await container
          .read(libraryActionsProvider)
          .addToQueue(TrackScope(track));
      expect(audio.intents, const [
        HistoryIntent.track('n1'),
        HistoryIntent.track('n1'),
      ]);
    });

    test('album and artist scopes carry no click before readiness', () async {
      await seedTestBinding(db, instanceId: 'srv-1'); // not reconciled
      await container
          .read(libraryActionsProvider)
          .addToQueue(const AlbumScope(artistId: 1, albumId: 2));
      await container
          .read(libraryActionsProvider)
          .playNext(const ArtistScope(artistId: 1));
      expect(audio.intents, [null, null]);
    });

    test('under readiness, album and artist scopes carry one collection '
        'intent', () async {
      await seedTestBinding(db, instanceId: 'srv-1', reconciled: true);
      await container
          .read(libraryActionsProvider)
          .addToQueue(const AlbumScope(artistId: 1, albumId: 2));
      await container
          .read(libraryActionsProvider)
          .playNext(const ArtistScope(artistId: 1));
      expect(
        [for (final it in audio.intents) (it?.entityType, it?.entityRef)],
        [('album', 'srv-1:2'), ('artist', 'srv-1:1')],
      );
    });

    test('row taps click the tapped track and surface the outcome', () async {
      final tracks = await repo.getTracksForScope(
        const ArtistScope(artistId: 1),
        offline: false,
      );
      final outcome = await container
          .read(libraryActionsProvider)
          .playFromList(tracks, 1, source: 'search');
      expect(outcome, isA<Accepted>());
      expect(audio.intents.single, HistoryIntent.track(tracks[1].uuidId));
      final query = await container
          .read(libraryActionsProvider)
          .playFrom(ListQuery(kind: MediaKind.tracks), tracks[0]);
      expect(query, isA<Accepted>());
      expect(audio.intents.last, HistoryIntent.track(tracks[0].uuidId));
    });
  });
}
