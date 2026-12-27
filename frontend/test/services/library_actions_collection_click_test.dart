// A collection Play next / Add to queue, as every Search, browse and card
// menu submits it through `LibraryActions`, records exactly one album/artist
// click once the queue is ready and none before. Real `PlaybackRequests`
// and real `ClickRecorder` over in-memory Drift; only the audio player is
// faked.
import 'dart:async';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/local_source_policy.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/playback/playback_target_resolver.dart';
import 'package:frontend/playback/queue_player.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/server_binding_gate.dart';

import '../helpers/fake_clock.dart';
import '../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../helpers/queue_fixtures.dart';
import '../helpers/server_binding.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

/// The audio player, faked: an optional current session that accepts
/// enqueues, and an activation that always succeeds.
class ClickPlayer extends QueuePlayer {
  ClickPlayer(
    this.sessionId, {
    this.shuffleOn = false,
    this.repeatMode = QueueRepeatMode.off,
  });
  final int? sessionId;
  final bool shuffleOn;
  final QueueRepeatMode repeatMode;
  final enqueued = <List<String>>[];
  final activated = <int>[];
  final issues = <Object?>[];

  @override
  AudioState build() => AudioState(
    queue: QueueSlice(sessionId: sessionId, repeatMode: repeatMode),
    shuffle: ShuffleSlice(shuffleOn: shuffleOn),
  );

  @override
  Future<EnqueueResult> enqueue(
    List<String> uuids,
    EnqueuePosition position, {
    required int expectedSessionId,
    MonotonicStopwatch? sinceSubmitted,
  }) async {
    enqueued.add(uuids);
    return const EnqueueApplied();
  }

  @override
  Future<ActivationResult> activatePreparedSession(
    int sessionId,
    PlaybackTarget target, {
    required bool autoPlay,
    required int requestRevision,
    required bool followsShuffle,
  }) async {
    activated.add(sessionId);
    return ActivationResult.accepted;
  }

  @override
  Future<void> reportIssues(
    Iterable<Object?> issues, {
    bool publish = true,
  }) async {
    if (publish) this.issues.addAll(issues);
    await issuesGate?.future;
  }

  /// When set, reporting issues (the missing-download reconcile) waits for it.
  Completer<void>? issuesGate;

  /// What Stop does to admission and the queue: a newer revision, no session.
  void simulateStop() {
    admitReplacement();
    state = const AudioState(queue: QueueSlice());
  }

  /// What a sync removal of every queued track does: the queue is gone, but
  /// no request was admitted.
  void simulateQueueEmptied() {
    state = const AudioState(queue: QueueSlice());
  }
}

/// A membership read that fails.
class _FailingBrowse extends BrowseRepository {
  _FailingBrowse(super.db);
  @override
  Future<List<TrackUI>> getTracksForScope(
    LibraryScope scope, {
    required bool offline,
  }) => Future.error(StateError('membership read failed'));
}

/// A server binding read that fails.
class _FailingBinding extends ServerBindingRepository {
  _FailingBinding(super.db);
  @override
  Future<ServerBindingRecord?> current() =>
      Future.error(StateError('binding read failed'));
}

late AppDatabase db;
late ProviderContainer container;
late ClickPlayer player;

// Artist 1 owns album 2 (tracks n1, n2) and album 1 (a1).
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

/// Files that exist on disk, as the resolver's stat sees them.
late Set<String> existingFiles;

/// When set, every file stat waits for it.
Completer<void>? statGate;

Future<void> start({
  required bool reconciled,
  String? instanceId = 'srv-1',
  int? sessionId = 7,
  bool offline = false,
  CodecSupport codecs = const CodecSupport.unknown(),
  bool failingMembership = false,
  bool failingBinding = false,
  bool failedServerCheck = false,
  bool shuffleOn = false,
  QueueRepeatMode repeatMode = QueueRepeatMode.off,
}) async {
  db = testDatabase();
  await seedLibrary(db, seed);
  await seedTestBinding(db, instanceId: instanceId, reconciled: reconciled);
  player = ClickPlayer(sessionId, shuffleOn: shuffleOn, repeatMode: repeatMode);
  existingFiles = {};
  statGate = null;
  container = testContainer(
    db: db,
    offline: offline,
    clock: FakeClock(),
    // A binding gate whose server check failed (playback then treats
    // streams like offline).
    gate: failedServerCheck
        ? FixedGate(BindingUnverified(StateError('unreachable')))
        : null,
    overrides: [
      queuePlayerProvider.overrideWith(() => player),
      codecSupportProvider.overrideWithValue(codecs),
      playbackTargetResolverProvider.overrideWith(
        (ref) => PlaybackTargetResolver(
          ref.read(queueRepositoryProvider),
          fileExists: (path) async {
            await statGate?.future;
            return existingFiles.contains(path);
          },
          localSources: ref.read(localSourcePolicyProvider),
        ),
      ),
      if (failingMembership)
        browseRepositoryProvider.overrideWith((ref) => _FailingBrowse(db)),
      if (failingBinding)
        serverBindingRepositoryProvider.overrideWith(
          (ref) => _FailingBinding(db),
        ),
    ],
  );
}

/// Records a usable download of [uuid] in [codec], present on disk unless
/// [onDisk] is false.
Future<void> download(
  String uuid, {
  String codec = 'flac',
  bool onDisk = true,
}) async {
  final path = '/downloads/$uuid.$codec';
  await (db.update(db.tracks)..where((t) => t.uuidId.equals(uuid))).write(
    TracksCompanion(
      filePath: Value(path),
      downloadedAtRevision: const Value(1),
      downloadedCodec: Value(codec),
    ),
  );
  if (onDisk) existingFiles.add(path);
}

Future<List<(String, String)>> clicks() async {
  await pumpEventQueue();
  final rows =
      await (db.select(db.historyEvents)
            ..where((e) => e.kind.equals('clicked'))
            ..orderBy([(e) => OrderingTerm(expression: e.localId)]))
          .get();
  return [for (final r in rows) (r.entityType, r.entityRef)];
}

LibraryActionControls actions() => container.read(libraryActionsProvider);

const album = AlbumScope(artistId: 1, albumId: 2);
const artist = ArtistScope(artistId: 1);

void main() {
  _readinessTests();
  _downloadedOnlyTests();
  _noClickTests();
  _playAndShuffleTests();
  _pickedListTests();
  _offlineQueueTests();
  _offlineNoQueueTests();
  _offlineSingleTrackTests();
  _supersessionTests();
}

void _readinessTests() {
  for (final hasSession in [true, false]) {
    final label = hasSession ? 'into the current queue' : 'with no queue';

    group('readiness present, $label', () {
      setUp(() => start(reconciled: true, sessionId: hasSession ? 7 : null));

      test('Play next on an album records exactly one album click', () async {
        expect(await actions().playNext(album), isA<Accepted>());
        expect(await clicks(), [('album', 'srv-1:2')]);
      });

      test(
        'Add to queue on an album records exactly one album click',
        () async {
          expect(await actions().addToQueue(album), isA<Accepted>());
          expect(await clicks(), [('album', 'srv-1:2')]);
        },
      );

      test(
        'Play next / Add to queue on an artist record one artist click',
        () async {
          expect(await actions().playNext(artist), isA<Accepted>());
          expect(await actions().addToQueue(artist), isA<Accepted>());
          expect(await clicks(), [
            ('artist', 'srv-1:1'),
            ('artist', 'srv-1:1'),
          ]);
        },
      );

      test(
        'the whole membership is queued, and no member track is clicked',
        () async {
          await actions().addToQueue(album);
          if (hasSession) {
            expect(player.enqueued, [
              ['n1', 'n2'],
            ]);
          } else {
            expect(
              player.activated,
              hasLength(1),
              reason: 'the no-session fallback started a queue',
            );
          }
          final refs = (await clicks()).map((c) => c.$2);
          expect(refs, isNot(contains('n1')));
          expect(refs, isNot(contains('n2')));
        },
      );
    });

    group('readiness absent, $label', () {
      setUp(() => start(reconciled: false, sessionId: hasSession ? 7 : null));

      test('collection queue actions work but record no click', () async {
        expect(await actions().playNext(album), isA<Accepted>());
        expect(await actions().addToQueue(artist), isA<Accepted>());
        expect(await clicks(), isEmpty);
      });
    });
  }
}

void _noClickTests() {
  group('a reconciled binding without an instance id', () {
    setUp(() => start(reconciled: true, instanceId: null));

    test('records no collection click', () async {
      expect(await actions().playNext(album), isA<Accepted>());
      expect(await clicks(), isEmpty);
    });
  });

  test('an empty collection submits nothing and records nothing', () async {
    await start(reconciled: true);
    expect(
      await actions().addToQueue(const AlbumScope(artistId: 1, albumId: 99)),
      isA<RejectedEmpty>(),
    );
    expect(await clicks(), isEmpty);
    expect(player.enqueued, isEmpty);
  });
  // A failure before the submit (membership or binding read) is the Failed
  // outcome, for the menus and the detail page alike.
  group('a failing read before the submit', () {
    for (final (label, membership, binding) in [
      ('membership', true, false),
      ('server binding', false, true),
    ]) {
      test('the $label read fails: every action ends Failed, nothing queued, '
          'no click', () async {
        await start(
          reconciled: true,
          failingMembership: membership,
          failingBinding: binding,
        );
        for (final action in [
          actions().playNext,
          actions().addToQueue,
          actions().play,
          actions().shuffle,
        ]) {
          expect(await action(album), isA<Failed>());
        }
        expect(player.enqueued, isEmpty);
        expect(player.activated, isEmpty);
        expect(await clicks(), isEmpty);
      });
    }
  });
}

void _playAndShuffleTests() {
  group('detail Play and Shuffle', () {
    for (final hasSession in [true, false]) {
      final label = hasSession
          ? 'replacing the current queue'
          : 'with no queue';

      test(
        'an accepted album Play records exactly one album click, $label',
        () async {
          await start(reconciled: true, sessionId: hasSession ? 7 : null);
          expect(await actions().play(album), isA<Accepted>());
          expect(player.activated, hasLength(1));
          expect(await clicks(), [('album', 'srv-1:2')]);
        },
      );

      test('an accepted artist Shuffle records exactly one artist click, '
          '$label', () async {
        await start(reconciled: true, sessionId: hasSession ? 7 : null);
        expect(await actions().shuffle(artist), isA<Accepted>());
        expect(player.activated, hasLength(1));
        expect(await clicks(), [('artist', 'srv-1:1')]);
      });
    }

    test(
      'Play and Shuffle before readiness play but record no click',
      () async {
        await start(reconciled: false);
        expect(await actions().play(album), isA<Accepted>());
        expect(await actions().shuffle(artist), isA<Accepted>());
        expect(player.activated, hasLength(2));
        expect(await clicks(), isEmpty);
      },
    );

    test('an empty collection plays nothing and records nothing', () async {
      await start(reconciled: true);
      expect(
        await actions().play(const AlbumScope(artistId: 1, albumId: 99)),
        isA<RejectedEmpty>(),
      );
      expect(
        await actions().shuffle(const ArtistScope(artistId: 42)),
        isA<RejectedEmpty>(),
      );
      expect(player.activated, isEmpty);
      expect(await clicks(), isEmpty);
    });

    test('offline, a collection whose downloads are all undecodable is '
        'rejected: no queue, no click', () async {
      await start(
        reconciled: true,
        offline: true,
        codecs: const CodecSupport({AudioCodecFamily.mp3}),
      );
      await download('n1');
      expect(await actions().play(album), isA<RejectedUnplayableOffline>());
      expect(player.activated, isEmpty);
      expect(await clicks(), isEmpty);
    });

    test('offline, a partly downloaded album plays its downloads with one '
        'album click', () async {
      await start(reconciled: true, offline: true);
      await download('n2');
      expect(await actions().play(album), isA<Accepted>());
      expect(player.activated, hasLength(1));
      expect(await clicks(), [('album', 'srv-1:2')]);
    });

    // A failed server check plays like offline: the membership follows the
    // rule every other play path uses.
    for (final (name, run) in [
      ('Play', (LibraryActionControls a) => a.play(album)),
      ('Shuffle', (LibraryActionControls a) => a.shuffle(album)),
    ]) {
      test('the server check failed (not offline): album $name queues only '
          'the downloaded members', () async {
        await start(reconciled: true, failedServerCheck: true);
        await download('n2');
        expect(await run(actions()), isA<Accepted>());
        final queued = await container
            .read(queueRepositoryProvider)
            .tracksInPlayOrder(player.activated.single);
        expect(
          queued.map((t) => t.uuidId),
          ['n2'],
          reason: 'n1 is not downloaded: it cannot play now',
        );
      });
    }
  });
}

void _downloadedOnlyTests() {
  for (final (name, run) in [
    ('Play', (LibraryActionControls a) => a.play(artist, downloadedOnly: true)),
    (
      'Shuffle',
      (LibraryActionControls a) => a.shuffle(artist, downloadedOnly: true),
    ),
    (
      'Play next',
      (LibraryActionControls a) => a.playNext(artist, downloadedOnly: true),
    ),
    (
      'Add to queue',
      (LibraryActionControls a) => a.addToQueue(artist, downloadedOnly: true),
    ),
  ]) {
    test('online, $name of what is downloaded of an artist takes only that, '
        'and is one click on the artist', () async {
      await start(reconciled: true);
      await download('n2');
      expect(await run(actions()), isA<Accepted>());
      final queued = player.enqueued.isNotEmpty
          ? player.enqueued.single
          : [
              for (final track
                  in await container
                      .read(queueRepositoryProvider)
                      .tracksInPlayOrder(player.activated.single))
                track.uuidId,
            ];
      expect(queued, ['n2']);
      expect(await clicks(), [('artist', 'srv-1:1')]);
    });
  }
}

void _pickedListTests() {
  group('Play on a picked list', () {
    /// The picked tracks in the order named, as the library shows them now.
    Future<TracksScope> picked(List<String> uuids) async {
      final all = await container
          .read(browseRepositoryProvider)
          .getTracksForScope(artist, offline: false);
      return TracksScope([
        for (final uuid in uuids) all.firstWhere((t) => t.uuidId == uuid),
      ]);
    }

    test('queues the list as given while the player shuffles; an empty list '
        'is refused and leaves that queue', () async {
      await start(
        reconciled: true,
        shuffleOn: true,
        repeatMode: QueueRepeatMode.all,
      );
      final outcome = await actions().play(await picked(['n2', 'a1', 'n1']));

      expect(outcome, isA<Accepted>());
      final sessionId = (outcome as Accepted).sessionId;
      expect(player.activated, [sessionId]);
      final snapshot = await container
          .read(queueRepositoryProvider)
          .getSessionSnapshot(sessionId);
      final session = snapshot!.session;
      expect(await playOrder(sessionId), ['n2', 'a1', 'n1']);
      expect(snapshot.currentItem?.uuidId, 'n2');
      expect(session.shuffleEnabled, isFalse);
      expect(session.repeatMode, 'all');
      expect(session.sourceType, 'selection');
      expect((session.sourceArtistId, session.sourceAlbumId), (null, null));

      final admitted = player.requestRevision;
      expect(await actions().play(const TracksScope([])), isA<RejectedEmpty>());
      expect(player.requestRevision, admitted, reason: 'nothing superseded');
      expect(player.activated, [sessionId]);
    });

    test('offline it queues only the downloaded tracks, in the order given, '
        'and refuses a list without any', () async {
      await start(reconciled: true, offline: true);
      await download('n1');
      await download('n2');

      expect(
        await actions().play(await picked(['n2', 'a1', 'n1'])),
        isA<Accepted>(),
      );
      expect(await playOrder(player.activated.single), ['n2', 'n1']);

      expect(
        await actions().play(await picked(['a1'])),
        isA<RejectedUnplayableOffline>(),
      );
      expect(player.activated, hasLength(1));
    });

    test('of two tracks records no click, of one a click on it', () async {
      await start(reconciled: true);
      expect(await actions().play(await picked(['n1', 'a1'])), isA<Accepted>());
      expect(await actions().play(await picked(['n2'])), isA<Accepted>());

      // Clicks are stored in the order they were accepted, so one of the
      // first list would be the first to arrive.
      final stored = await db
          .select(db.historyEvents)
          .watch()
          .firstWhere((rows) => rows.isNotEmpty);
      expect(
        [for (final e in stored) (e.kind, e.entityType, e.entityRef)],
        [('clicked', 'track', 'n2')],
      );
    });

    test('a single track plays as a picked list of one, with a click on '
        'it', () async {
      await start(reconciled: true, shuffleOn: true);
      final track = (await picked(['a1'])).tracks.single;
      expect(await actions().play(TrackScope(track)), isA<Accepted>());

      final snapshot = await container
          .read(queueRepositoryProvider)
          .getSessionSnapshot(player.activated.single);
      expect(await playOrder(player.activated.single), ['a1']);
      expect(snapshot!.session.sourceType, 'selection');
      expect(snapshot.session.shuffleEnabled, isFalse);
      expect(await clicks(), [('track', 'a1')]);
    });
  });
}

Future<List<String>> playOrder(int sessionId) async => [
  for (final entry
      in await container
          .read(queueRepositoryProvider)
          .tracksInPlayOrder(sessionId))
    entry.uuidId,
];

void _offlineQueueTests() {
  // Offline, with a queue already active, Play next / Add to queue on a
  // collection queue only the members this device can play (the resolver's
  // local-playability rule); none playable ends RejectedUnplayableOffline
  // with nothing queued and no click.
  group('offline enqueue into an active queue', () {
    const mp3Only = CodecSupport({AudioCodecFamily.mp3});

    test('a partly undecodable album queues only the playable members, '
        'with one album click', () async {
      await start(reconciled: true, offline: true, codecs: mp3Only);
      await download('n1', codec: 'flac'); // undecodable here
      await download('n2', codec: 'mp3');
      expect(await actions().playNext(album), isA<Accepted>());
      expect(player.enqueued, [
        ['n2'],
      ]);
      expect(await clicks(), [('album', 'srv-1:2')]);
    });

    test('an artist keeps its order across the playable members', () async {
      await start(reconciled: true, offline: true, codecs: mp3Only);
      await download('n1', codec: 'mp3');
      await download('n2', codec: 'flac');
      await download('a1', codec: 'mp3');
      expect(await actions().addToQueue(artist), isA<Accepted>());
      expect(player.enqueued, [
        ['a1', 'n1'],
      ]);
      expect(await clicks(), [('artist', 'srv-1:1')]);
    });

    test('all downloads undecodable: RejectedUnplayableOffline, nothing '
        'queued, no click', () async {
      await start(reconciled: true, offline: true, codecs: mp3Only);
      await download('n1', codec: 'flac');
      await download('n2', codec: 'flac');
      expect(await actions().playNext(album), isA<RejectedUnplayableOffline>());
      expect(
        await actions().addToQueue(album),
        isA<RejectedUnplayableOffline>(),
      );
      expect(player.enqueued, isEmpty);
      expect(await clicks(), isEmpty);
    });

    test('downloads missing on disk: RejectedUnplayableOffline, the missing '
        'files reported, no click', () async {
      await start(reconciled: true, offline: true);
      await download('n1', onDisk: false);
      await download('n2', onDisk: false);
      expect(
        await actions().addToQueue(album),
        isA<RejectedUnplayableOffline>(),
      );
      expect(player.enqueued, isEmpty);
      expect(await clicks(), isEmpty);
      expect(
        player.issues.whereType<LocalFileMissing>().map((i) => i.trackUuid),
        unorderedEquals(['n1', 'n2']),
      );
    });

    test('a single undecodable track is rejected the same way', () async {
      await start(reconciled: true, offline: true, codecs: mp3Only);
      await download('n1', codec: 'flac');
      final track =
          (await container
                  .read(browseRepositoryProvider)
                  .getTracksForScope(album, offline: true))
              .single;
      expect(
        await actions().playNext(TrackScope(track)),
        isA<RejectedUnplayableOffline>(),
      );
      expect(player.enqueued, isEmpty);
      expect(await clicks(), isEmpty);
    });

    test('online, the whole membership is queued as before', () async {
      await start(reconciled: true, codecs: mp3Only);
      await download('n1', codec: 'flac', onDisk: false);
      expect(await actions().playNext(album), isA<Accepted>());
      expect(player.enqueued, [
        ['n1', 'n2'],
      ]);
      expect(await clicks(), [('album', 'srv-1:2')]);
    });

    test('a replacement submitted while the files are checked supersedes '
        'the enqueue: nothing queued, no collection click', () async {
      await start(reconciled: true, offline: true);
      await download('n1');
      await download('n2');
      statGate = Completer<void>();
      final enqueue = actions().addToQueue(album);
      await pumpEventQueue();
      final play = container
          .read(playbackRequestsProvider)
          .submit(PlayList(['a1'], 0, const ListSource('search')));
      statGate!.complete();
      await download('a1');
      expect(await enqueue, isA<Superseded>());
      await play;
      expect(player.enqueued, isEmpty);
      expect((await clicks()).where((c) => c.$1 == 'album'), isEmpty);
    });
  });
}

const mp3Only = CodecSupport({AudioCodecFamily.mp3});

Future<List<String>> queued(int sessionId) async {
  final rows =
      await (db.select(db.queueSessionItems)
            ..where((i) => i.sessionId.equals(sessionId))
            ..orderBy([(i) => OrderingTerm(expression: i.position)]))
          .get();
  return [for (final r in rows) r.uuidId];
}

void _offlineNoQueueTests() {
  // The offline filter covers the no-session fallback too, so every Play
  // next / Add to queue offline queues only what this device can play.
  group('offline enqueue with no queue', () {
    test('a partly undecodable album starts a queue of only the playable '
        'members, with one album click', () async {
      await start(
        reconciled: true,
        offline: true,
        sessionId: null,
        codecs: mp3Only,
      );
      await download('n1', codec: 'flac'); // undecodable here
      await download('n2', codec: 'mp3');
      expect(await actions().playNext(album), isA<Accepted>());
      expect(player.activated, hasLength(1));
      expect(await queued(player.activated.single), ['n2']);
      expect(await clicks(), [('album', 'srv-1:2')]);
    });

    test('all downloads undecodable: RejectedUnplayableOffline, no queue '
        'started, no click', () async {
      await start(
        reconciled: true,
        offline: true,
        sessionId: null,
        codecs: mp3Only,
      );
      await download('n1', codec: 'flac');
      await download('n2', codec: 'flac');
      expect(
        await actions().addToQueue(album),
        isA<RejectedUnplayableOffline>(),
      );
      expect(player.activated, isEmpty);
      expect(await db.select(db.queueSessions).get(), isEmpty);
      expect(await clicks(), isEmpty);
    });

    test(
      'downloads missing on disk: rejected, the missing files reported',
      () async {
        await start(reconciled: true, offline: true, sessionId: null);
        await download('n1', onDisk: false);
        await download('n2', onDisk: false);
        expect(
          await actions().playNext(album),
          isA<RejectedUnplayableOffline>(),
        );
        expect(player.activated, isEmpty);
        expect(await clicks(), isEmpty);
        expect(
          player.issues.whereType<LocalFileMissing>().map((i) => i.trackUuid),
          unorderedEquals(['n1', 'n2']),
        );
      },
    );
  });
}

void _offlineSingleTrackTests() {
  group('offline enqueue with no queue', () {
    // A single track follows the same offline rule with no queue.
    Future<TrackScope> trackScope(String uuid) async => TrackScope(
      (await container
              .read(browseRepositoryProvider)
              .getTracksForScope(album, offline: false))
          .firstWhere((t) => t.uuidId == uuid),
    );

    test('a single undecodable track with no queue: rejected, no queue '
        'started, no click', () async {
      await start(
        reconciled: true,
        offline: true,
        sessionId: null,
        codecs: mp3Only,
      );
      await download('n1', codec: 'flac');
      expect(
        await actions().addToQueue(await trackScope('n1')),
        isA<RejectedUnplayableOffline>(),
      );
      expect(player.activated, isEmpty);
      expect(await db.select(db.queueSessions).get(), isEmpty);
      expect(await clicks(), isEmpty);
    });

    test('a single playable track with no queue starts a queue of it, with '
        'one track click', () async {
      await start(
        reconciled: true,
        offline: true,
        sessionId: null,
        codecs: mp3Only,
      );
      await download('n2', codec: 'mp3');
      expect(await actions().playNext(await trackScope('n2')), isA<Accepted>());
      expect(await queued(player.activated.single), ['n2']);
      final recorded = await clicks();
      expect(recorded, hasLength(1));
      expect(recorded.single.$1, 'track');
    });

    // The queue that existed at admission vanished (no newer request) while
    // the files were checked.
    test('a queue emptied during the offline file checks: Superseded, no new '
        'queue, no click', () async {
      await start(reconciled: true, offline: true);
      await download('n1');
      await download('n2');
      statGate = Completer<void>();
      final pending = actions().addToQueue(album);
      await pumpEventQueue();
      player.simulateQueueEmptied();
      statGate!.complete();
      expect(await pending, isA<Superseded>());
      expect(player.activated, isEmpty);
      expect(player.enqueued, isEmpty);
      expect(await db.select(db.queueSessions).get(), isEmpty);
      expect(await clicks(), isEmpty);
    });

    test(
      'online with no queue, the whole membership starts the queue',
      () async {
        await start(reconciled: true, sessionId: null, codecs: mp3Only);
        await download('n1', codec: 'flac', onDisk: false);
        expect(await actions().addToQueue(album), isA<Accepted>());
        expect(await queued(player.activated.single), ['n1', 'n2']);
      },
    );
  });
}

void _supersessionTests() {
  // The missing-download reconcile is awaited after the file checks; a Stop
  // or a replacement admitted then must still win.
  group('supersession after the issues are reported', () {
    Future<Future<PlaybackOutcome>> enqueueHeldAtIssues() async {
      await start(reconciled: true, offline: true);
      await download('n1', onDisk: false); // a missing file: one issue
      await download('n2');
      player.issuesGate = Completer<void>();
      final pending = actions().addToQueue(album);
      for (var i = 0; i < 20 && player.issues.isEmpty; i++) {
        await pumpEventQueue();
      }
      expect(player.issues, isNotEmpty, reason: 'held while reporting');
      return pending;
    }

    test('a Stop while the missing file is reconciled: nothing starts, '
        'nothing queued, no click', () async {
      final pending = await enqueueHeldAtIssues();
      player.simulateStop();
      player.issuesGate!.complete();
      expect(await pending, isA<Superseded>());
      expect(player.activated, isEmpty, reason: 'no fallback queue after Stop');
      expect(player.enqueued, isEmpty);
      expect(await clicks(), isEmpty);
    });

    test('a replacement admitted while the missing file is reconciled '
        'supersedes the enqueue', () async {
      final pending = await enqueueHeldAtIssues();
      player.admitReplacement();
      player.issuesGate!.complete();
      expect(await pending, isA<Superseded>());
      expect(player.enqueued, isEmpty);
      expect(await clicks(), isEmpty);
    });
  });
}
