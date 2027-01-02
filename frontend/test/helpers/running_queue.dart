import 'dart:async';
import 'dart:math' show Random;

import 'package:drift/drift.dart' show QueryInterceptor, Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/models/queue_repeat_mode.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_service_bridge.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/playback/playback_target_resolver.dart';
import 'package:frontend/playback/queue_player.dart';
import 'package:frontend/playback/queue_window.dart';
import 'package:frontend/playback/source_failure_classifier.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/session_readiness.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_audio_focus.dart' show FakeAudioSessionPort;
import 'fake_clock.dart';
import 'fake_playback_engine.dart';
import 'fixed_random.dart';
import 'library_fixture.dart';
import 'logged_failures.dart';
import 'no_server_api.dart';
import 'queue_fixtures.dart';
import 'run_async_until.dart';
import 'server_binding.dart';
import 'stamped_server.dart' show trackJson;
import 'stub_track_sync.dart';
import 'sync_tombstone.dart';
import 'test_container.dart';
import 'test_database.dart';
import 'test_offline.dart';

/// The stored queue. One read or write of it can be made to fail, and a test
/// can act as its next edit begins.
class _QueueStore extends QueueRepository {
  _QueueStore(super.db, {super.random});

  bool failMetadataReadAfterRemoval = false;
  int failedMetadataReadsAfterAdd = 0;
  int _failedMetadataReads = 0;
  int? failTrackReadExceptOf;
  bool failOrderWrite = false;
  bool failPlaceWrites = false;
  bool failRepeatWrite = false;
  void Function()? asNextWriteBegins;
  void Function()? asNextEntryIsRead;
  void Function()? asNextQueueIsWritten;

  /// The tracks of every queue that was written, oldest first.
  final createdQueues = <String>[];

  /// Each is called once, as the rows of an edit have been written and its
  /// transaction is still open.
  final asEditsAreWritten = <void Function()>[];

  HeldDeletions? held;

  /// When set, the next stretch that is read to go behind the loaded one is
  /// handed on only once it completes. [stretchRead] tells that it was read.
  Completer<void>? heldStretch;
  final stretchRead = Completer<void>();

  @override
  Future<List<QueuePlaybackEntry>> getPlaybackEntries(
    int sessionId, {
    int startPlayPosition = 0,
    int? limit,
  }) async {
    final entries = await super.getPlaybackEntries(
      sessionId,
      startPlayPosition: startPlayPosition,
      limit: limit,
    );
    final held = limit == QueueWindow.hydrationChunk ? heldStretch : null;
    if (held != null) {
      heldStretch = null;
      stretchRead.complete();
      await held.future;
    }
    return entries;
  }

  @override
  Future<bool> discardSession(int sessionId) async {
    await held?._wait();
    return super.discardSession(sessionId);
  }

  void _editWritten() {
    if (asEditsAreWritten.isNotEmpty) asEditsAreWritten.removeAt(0)();
  }

  @override
  Future<T> writeAtomically<T>(Future<T> Function() body) =>
      super.writeAtomically(() {
        asNextWriteBegins?.call();
        asNextWriteBegins = null;
        return body();
      });

  @override
  Future<int> createSessionFromExplicitList({
    required String sourceType,
    int? sourceArtistId,
    int? sourceAlbumId,
    required List<String> trackUuids,
    int currentIndex = 0,
    QueueRepeatMode repeatMode = QueueRepeatMode.off,
    bool shuffleEnabled = false,
    bool activate = true,
    List<int>? playOrder,
  }) async {
    createdQueues.add(trackUuids.join());
    final sessionId = await super.createSessionFromExplicitList(
      sourceType: sourceType,
      sourceArtistId: sourceArtistId,
      sourceAlbumId: sourceAlbumId,
      trackUuids: trackUuids,
      currentIndex: currentIndex,
      repeatMode: repeatMode,
      shuffleEnabled: shuffleEnabled,
      activate: activate,
      playOrder: playOrder,
    );
    asNextQueueIsWritten?.call();
    asNextQueueIsWritten = null;
    return sessionId;
  }

  @override
  Future<QueuePlaybackEntry?> getPlaybackEntryForItem(
    int sessionId,
    int itemId,
  ) async {
    final entry = await super.getPlaybackEntryForItem(sessionId, itemId);
    asNextEntryIsRead?.call();
    asNextEntryIsRead = null;
    return entry;
  }

  @override
  Future<void> removeItems(int sessionId, List<int> itemIds) async {
    await super.removeItems(sessionId, itemIds);
    _editWritten();
    _failedMetadataReads = failMetadataReadAfterRemoval ? 1 : 0;
    failMetadataReadAfterRemoval = false;
  }

  @override
  Future<void> updatePlaybackCursor({
    required int sessionId,
    required int currentItemId,
    required int positionMs,
  }) async {
    if (failPlaceWrites) throw StateError('disk is full');
    await super.updatePlaybackCursor(
      sessionId: sessionId,
      currentItemId: currentItemId,
      positionMs: positionMs,
    );
  }

  @override
  Future<void> replacePlayOrder(int sessionId, List<int> itemIds) async {
    if (failOrderWrite) {
      failOrderWrite = false;
      throw StateError('order write refused');
    }
    await super.replacePlayOrder(sessionId, itemIds);
    _editWritten();
    _failedMetadataReads = failedMetadataReadsAfterAdd;
    failedMetadataReadsAfterAdd = 0;
  }

  @override
  Future<void> updateRepeatMode(int sessionId, QueueRepeatMode mode) async {
    if (failRepeatWrite) {
      failRepeatWrite = false;
      throw StateError('repeat write refused');
    }
    await super.updateRepeatMode(sessionId, mode);
  }

  @override
  Future<List<QueuePlaybackEntry>> getPlaybackEntriesForItemIds(
    int sessionId,
    Iterable<int> itemIds,
  ) async {
    if (_failedMetadataReads > 0) {
      _failedMetadataReads--;
      throw StateError('metadata read refused');
    }
    return super.getPlaybackEntriesForItemIds(sessionId, itemIds);
  }

  @override
  Future<QueueTrackEntry?> getTrackForItem(int sessionId, int itemId) async {
    final spared = failTrackReadExceptOf;
    if (spared != null && spared != itemId) {
      failTrackReadExceptOf = null;
      throw StateError('track read refused');
    }
    return super.getTrackForItem(sessionId, itemId);
  }
}

/// Deletions of whole queues that wait for [release] or [fail].
class HeldDeletions {
  final _asked = Completer<void>();
  final _released = Completer<void>();

  /// Completes when the first deletion is asked for.
  Future<void> get asked => _asked.future;
  bool get wasAsked => _asked.isCompleted;

  void release() => _released.complete();
  void fail() => _released.completeError(StateError('refused'));

  Future<void> _wait() {
    if (!_asked.isCompleted) _asked.complete();
    return _released.future;
  }
}

/// The queue [uuids] as an earlier run of the app left it: at the track [at],
/// [position] into it.
class SavedPlace {
  const SavedPlace(
    this.uuids, {
    required this.at,
    required this.position,
    this.repeat = QueueRepeatMode.off,
  });

  final List<String> uuids;
  final String at;
  final Duration position;
  final QueueRepeatMode repeat;

  Future<void> _store(AppDatabase db) async {
    final repo = QueueRepository(db);
    final sessionId = await repo.createSessionFromExplicitList(
      sourceType: 'search',
      trackUuids: uuids,
      currentIndex: uuids.indexOf(at),
      repeatMode: repeat,
    );
    final current = (await repo.getSessionSnapshot(sessionId))!.currentItem!;
    await repo.updatePlaybackCursor(
      sessionId: sessionId,
      currentItemId: current.itemId,
      positionMs: position.inMilliseconds,
    );
  }
}

/// A server that answers only what it is asked of the tracks in
/// [fileVersions].
class TrackServer extends TracksApi {
  TrackServer() : super(api: noServerApi());

  final fileVersions = <String, int>{};

  /// The codecs of their files, where the server names one.
  final codecs = <String, String>{};

  /// The tracks that were asked for, oldest first.
  final asked = <String>[];

  /// When set, the next answer waits for it.
  Completer<void>? heldAnswer;

  @override
  Future<ClientTrackDto> getTrack(String uuidId) async {
    asked.add(uuidId);
    final held = heldAnswer;
    heldAnswer = null;
    await held?.future;
    final version = fileVersions[uuidId];
    if (version == null) return super.getTrack(uuidId);
    return ClientTrackDto.fromJson(
      trackJson(uuidId, fileVersion: version, codec: codecs[uuidId]),
    );
  }
}

/// The engine of a [RunningQueue].
class QueueEngine extends TokenAwareFakeEngine {
  /// When set, the sound of the next stop ends only once this completes.
  Completer<void>? heldStop;

  @override
  Future<void> stop() async {
    final held = heldStop;
    heldStop = null;
    if (held != null) await held.future;
    await super.stop();
  }
}

/// Tracks `f0` to `f59`: more than the engine is ever given ahead of the
/// playing one.
final sixtyTracks = [for (var i = 0; i < 60; i++) 'f$i'];

/// The real queue player and its requests over an in-memory library, with a
/// fake engine. The track with the uuid `x` has the title `Track x`.
class RunningQueue {
  RunningQueue._(
    this.db, {
    required bool offline,
    Random? random,
    PlaybackEngine? playedBy,
  }) : _playedBy = playedBy,
       _offline = TestOffline(offline),
       _random = random ?? FixedRandom(0);

  final AppDatabase db;
  final engine = QueueEngine();

  /// The engine the player has in place of [engine], if a test brings one.
  final PlaybackEngine? _playedBy;
  final sync = RecordingTrackSync();
  final server = TrackServer();
  final clock = FakeClock();

  /// What the media session of the operating system is told.
  final mediaSession = AudioServiceBridge();
  final TestOffline _offline;

  /// Idle until a test has it check a server ([verifyGate]).
  late final gate = ControlledGate(db);

  /// What shuffles draw from. The lowest draws, unless a test brings its own,
  /// give an order that can be worked out by hand: c d e becomes d e c.
  final Random _random;
  final _downloaded = <String>{};
  final _downloadVersions = StreamController<int>();

  /// What the play and queue actions that failed left in the log.
  final failures = LoggedFailures();
  final _tasks = <Future<void>>[];
  final _startedUp = Completer<void>();
  late final _store = _QueueStore(db, random: _random);
  QueueRepository get repo => _store;
  late final fixture = LibraryFixture(db);
  late final ProviderContainer container;

  /// The app is started with [saved] as the queue of the last run and with the
  /// tracks [downloaded] on the device. With a [readiness] that is not marked
  /// yet, the start waits for [becomeReady].
  static Future<RunningQueue> create(
    List<String> library, {
    QueryInterceptor? interceptor,
    SavedPlace? saved,
    List<String> downloaded = const [],
    bool offline = false,
    Random? random,
    ApiClient? api,
    PlaybackEngine? playedBy,
    SessionReadiness? readiness,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final db = testDatabase(interceptor: interceptor);
    await seedTestBinding(db);
    final queue = RunningQueue._(
      db,
      offline: offline,
      random: random,
      playedBy: playedBy,
    );
    await queue.fixture.insertSingles(library);
    for (final uuid in downloaded) {
      await queue.download(uuid);
    }
    if (saved != null) await saved._store(db);
    queue._open(api ?? noServerApi(), readiness);
    if (readiness == null) await queue._started();
    return queue;
  }

  Future<void> _started() async {
    await _startedUp.future;
    await settled();
  }

  /// The session is ready now; waits for what the start then does.
  Future<void> becomeReady() {
    container.read(sessionReadinessProvider).markReady();
    return _started();
  }

  /// From now on the place in the queue cannot be written, as on a full disk.
  void failPlaceWrites() => _store.failPlaceWrites = true;

  void _open(ApiClient api, SessionReadiness? readiness) {
    final session = FakeAudioSessionPort();
    addTearDown(session.controller.close);
    addTearDown(gate.dispose);
    addTearDown(_downloadVersions.close);
    _downloadVersions.add(_downloaded.length);
    container = testContainer(
      db: db,
      api: api,
      clock: clock,
      gate: gate.gate,
      settings: const AppSettings(),
      overrides: [
        coverArtCacheProvider.overrideWithValue(CoverArtCacheManager.noop()),
        sessionReadinessProvider.overrideWithValue(
          readiness ?? (SessionReadiness()..markReady()),
        ),
        offlineModeProvider.overrideWith(() => _offline),
        playbackEngineProvider.overrideWithValue(_playedBy ?? engine),
        trackSyncProvider.overrideWith(() => sync),
        tracksApiProvider.overrideWithValue(server),
        failures.override,
        audioSessionPortProvider.overrideWithValue(session),
        audioServiceProvider.overrideWithValue(mediaSession),
        queueRandomProvider.overrideWithValue(_random),
        queueRepositoryProvider.overrideWithValue(repo),
        playbackTargetResolverProvider.overrideWithValue(
          PlaybackTargetResolver(repo, fileExists: _isOnDevice),
        ),
        downloadStatusVersionProvider.overrideWith(
          (ref) => _downloadVersions.stream,
        ),
        sourceFailureClassifierProvider.overrideWith(
          (ref) => SourceFailureClassifier(
            fileExists: _isOnDevice,
            trackKnownLocally: (uuid) async =>
                (await db.getTrackByUuid(uuid)).isNotEmpty,
            askTrack: (uuid) => askTrackVia(server, uuid),
            isOffline: () => ref.read(offlineModeProvider),
          ),
        ),
        queuePlayerProvider.overrideWith(
          () => QueuePlayer(onTask: _taskStarted),
        ),
      ],
    );
    container.listen(queuePlayerProvider, (_, _) {});
  }

  void _taskStarted(String task, Future<void> settled) {
    _tasks.add(settled);
    _awaitedTasks.remove(task)?.complete((settled: settled));
    if (task == 'startup restore') _startedUp.complete(settled);
  }

  final _awaitedTasks = <String, Completer<({Future<void> settled})>>{};

  /// The next task called [task] that the player starts on its own, once it
  /// has started.
  Future<({Future<void> settled})> nextTask(String task) =>
      (_awaitedTasks[task] = Completer()).future;

  QueuePlayer get player => container.read(queuePlayerProvider.notifier);
  AudioState get state => container.read(queuePlayerProvider);

  /// The playback issues published from now on.
  List<PlaybackIssue> collectIssues() {
    final issues = <PlaybackIssue>[];
    final heard = container
        .read(playbackIssueBusProvider)
        .issues
        .listen(issues.add);
    addTearDown(heard.cancel);
    return issues;
  }

  /// Waits until every task the player started on its own has ended.
  Future<void> settled() async {
    while (_tasks.isNotEmpty) {
      final running = [..._tasks];
      _tasks.clear();
      await Future.wait(running);
    }
  }

  /// Records a download of [uuid] in [codec] whose file is there.
  Future<void> download(String uuid, {String? codec}) async {
    final path = '/downloads/$uuid';
    _downloaded.add(path);
    await (db.update(db.tracks)..where((t) => t.uuidId.equals(uuid))).write(
      TracksCompanion(filePath: Value(path), downloadedCodec: Value(codec)),
    );
  }

  Future<bool> _isOnDevice(String path) async => _downloaded.contains(path);

  /// The file of the download of [uuid] is gone; its record is not.
  void loseFile(String uuid) => _downloaded.remove('/downloads/$uuid');

  /// The download of [uuid] ends, and the player has heard of it.
  Future<void> downloadLands(String uuid) async {
    await download(uuid);
    final heard = nextTask('download refresh');
    _downloadVersions.add(_downloaded.length);
    await (await heard).settled;
  }

  void goOffline() {
    container.read(offlineModeProvider);
    _offline.set(true);
  }

  /// Streams can be played again; waits for what the player makes of it.
  Future<void> goOnline() async {
    _offline.set(false);
    await container.pump();
    await settled();
  }

  Future<PlaybackOutcome> request(PlaybackRequest request) async {
    final outcome = await container
        .read(playbackRequestsProvider)
        .submit(request);
    await settled();
    return outcome;
  }

  Future<Accepted> submit(PlaybackRequest accepted) async =>
      await request(accepted) as Accepted;

  /// Starts a new queue of [uuids] that plays [at].
  Future<void> start(List<String> uuids, {required String at}) =>
      submit(PlayList(uuids, uuids.indexOf(at), const ListSource('search')));

  Future<PlayNextReceipt> playNext(List<String> uuids) async {
    final accepted = await submit(Enqueue(uuids, EnqueuePosition.next));
    return (accepted.addition! as PlaysNext).receipt;
  }

  Future<void> addToQueue(List<String> uuids) =>
      submit(Enqueue(uuids, EnqueuePosition.end));

  /// Runs [trigger] and waits until the player shows a state that [matches].
  Future<void> shownAfter(
    FutureOr<void> Function() trigger,
    bool Function(AudioState state) matches,
  ) async {
    await waitForEmission<AudioState>(
      subscribe: (onValue) => container
          .listen(queuePlayerProvider, (_, state) => onValue(state))
          .close,
      matches: matches,
      trigger: trigger,
    );
    await settled();
  }

  /// Runs [move] and waits until the player shows another entry.
  Future<void> moved(Future<void> Function() move) {
    final from = state.queue.currentItemId;
    return shownAfter(move, (state) => state.queue.currentItemId != from);
  }

  Future<void> skipNext() => moved(player.skipNext);

  HeldDeletions holdDeletions() => _store.held = HeldDeletions();

  /// The current track plays on to [position], and its place is saved.
  Future<void> playTo(Duration position) async {
    engine.emitPlayerState(
      const EngineTransportState(true, EngineProcessingState.ready),
    );
    await shownAfter(
      () => engine.emitPosition(position),
      (state) => state.playback.position == position,
    );
  }

  /// The current track plays to its end with nothing after it.
  Future<void> playToTheEnd() async {
    for (final report in const [
      EngineTransportState(true, EngineProcessingState.ready),
      EngineTransportState(false, EngineProcessingState.completed),
    ]) {
      if (state.playback.processing == report.processingState) continue;
      await shownAfter(
        () => engine.emitPlayerState(report),
        (state) => state.playback.processing == report.processingState,
      );
    }
  }

  /// A sync takes [uuids] out of the library and the stored queues. The player
  /// has not heard of it yet. Returns the queues it changed.
  Future<Set<int>> syncDeletes(List<String> uuids) async {
    final result = await applySyncTombstone(db, uuids, queueRepository: repo);
    return result.affectedQueueSessionIds;
  }

  /// Every track of the library has the file version [version] here.
  Future<void> setFileVersions(int version) =>
      db.update(db.tracks).write(TracksCompanion(fileVersion: Value(version)));

  /// The server has the file [version] of [uuid] by now, and a sync that brings
  /// it has ended. Waits for the new file to be loaded, and [untilSettled]
  /// for every other task as well.
  Future<void> syncBringsFile(
    String uuid,
    int version, {
    bool untilSettled = true,
  }) async {
    final heard = nextTask('new files');
    server.fileVersions[uuid] = version;
    sync.set(const TrackSyncState(isSyncing: true));
    await (db.update(db.tracks)..where((t) => t.uuidId.equals(uuid))).write(
      TracksCompanion(fileVersion: Value(version)),
    );
    sync.set(const TrackSyncState());
    await (await heard).settled;
    if (untilSettled) await settled();
  }

  /// The version each loaded stream was built for, by track.
  Future<Map<String, int?>> loadedVersions() async => {
    for (final entry in await entries())
      if (engine.builtVersions.containsKey(entry.itemId))
        entry.uuidId: engine.builtVersions[entry.itemId],
  };

  /// A sync has taken [uuids] out, and has told the player.
  Future<void> syncedDeletionOf(List<String> uuids) async {
    await player.reconcileAfterSyncQueueMutation(await syncDeletes(uuids));
    await settled();
  }

  /// [change] is saved for the track [uuid], as by an edit or a sync.
  Future<void> saveMetadata(String uuid, TrackmetadataCompanion change) =>
      (db.update(
        db.trackmetadata,
      )..where((t) => t.uuidId.equals(uuid))).write(change);

  /// Runs [press] once the next queue is written and before it starts.
  void pressAsNextQueueIsWritten(void Function() press) =>
      _store.asNextQueueIsWritten = press;

  /// The engine plays on to the entry [itemId] while the store begins the next
  /// queue edit. The player has not heard of it yet.
  void moveOnAsNextWriteBegins(int itemId) =>
      _store.asNextWriteBegins = () => engine.commitSilently(itemId);

  /// The engine plays on to the first of [itemIds] when the rows of the next
  /// queue edit have been written, to the second when those of the edit after
  /// that have been, and so on. The player has not heard of it yet.
  void moveOnAsEditsAreWritten(List<int> itemIds) =>
      _store.asEditsAreWritten.addAll([
        for (final itemId in itemIds) () => engine.commitSilently(itemId),
      ]);

  /// The engine plays on to the entry [itemId] during the next read of a single
  /// entry of the queue. The player has not heard of it yet.
  void moveOnAsNextEntryIsRead(int itemId) =>
      _store.asNextEntryIsRead = () => engine.commitSilently(itemId);

  /// Takes back what of [moveOnAsEditsAreWritten] no edit has come to.
  void forgetMoves() => _store.asEditsAreWritten.clear();

  /// The tracks of every queue that was written, each as one text, oldest
  /// first.
  List<String> get createdQueues => _store.createdQueues;

  /// The stored queue in play order.
  Future<List<QueuePlaybackEntry>> entries() async {
    final sessionId = state.queue.sessionId;
    return sessionId == null ? [] : repo.getPlaybackEntries(sessionId);
  }

  Future<List<String>> uuids() async => [
    for (final entry in await entries()) entry.uuidId,
  ];

  Future<List<int>> itemIds() async => [
    for (final entry in await entries()) entry.itemId,
  ];

  /// Everything stored of the queue: each entry with its places and kind, then
  /// the entry the session stands on.
  Future<List<Object?>> stored() async => [
    for (final e in await entries())
      '${e.playPosition} ${e.uuidId}#${e.itemId} '
          '${e.queueType} ${e.canonicalPosition}',
    (await repo.getActiveSession())?.currentItemId,
  ];

  /// The place the next start goes back to: the track and the milliseconds.
  Future<(String?, int?)> storedPlace() async {
    final saved = await repo.getActiveSessionSnapshot();
    return (saved?.currentItem?.uuidId, saved?.session.currentPositionMs);
  }

  /// The tracks of every stored queue in play order, each as one text, the
  /// oldest queue first.
  Future<List<String>> storedQueues() async => [
    for (final session in await db.select(db.queueSessions).get())
      [
        for (final entry in await repo.getPlaybackEntries(session.id))
          entry.uuidId,
      ].join(),
  ];

  /// The track shown, its position and whether it is to play.
  (String?, Duration, bool) get shown => (
    state.playback.currentTrack?.uuidId,
    state.playback.position,
    state.playback.playWhenReady,
  );

  /// What playback stands on, and every engine call that a listener hears.
  List<Object?> sound() => [
    engine.currentItemId,
    engine.position,
    engine.wantsPlaying,
    engine.playCalls,
    engine.pauseCalls,
    engine.stopCalls,
    engine.seedCalls.length,
    engine.seekedItems.length,
  ];

  /// The engine holds one unbroken stretch of the stored queue, the playing
  /// entry in it.
  Future<void> expectLoadedAsStored() async {
    final stored = await itemIds();
    final loaded = engine.loadedItemIds;
    final from = stored.indexOf(loaded.first);
    expect(from, isNonNegative, reason: 'a removed entry is still loaded');
    expect(loaded, stored.skip(from).take(loaded.length));
    expect(engine.loadedPlayPositions, [
      for (var i = 0; i < loaded.length; i++) from + i,
    ]);
    expect(loaded, contains(engine.currentItemId));
  }

  /// Holds the next stretch that is read to go behind the loaded one, until
  /// [release].
  ({Future<void> read, void Function() release}) holdNextStretch() {
    final held = _store.heldStretch = Completer<void>();
    return (read: _store.stretchRead.future, release: held.complete);
  }

  /// Waits until the engine holds [uuid].
  Future<void> loaded(String uuid) async {
    while (!(await loadedVersions()).containsKey(uuid)) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// Makes the store refuse to delete the queue entry [itemId].
  Future<void> refuseRemovalOf(int itemId) => refuseQueueRemoval(db, itemId);

  Future<void> allowRemovals() => allowQueueRemovals(db);

  /// The next write of a play order fails.
  void failNextOrderWrite() => _store.failOrderWrite = true;

  /// The next write of a repeat mode fails.
  void failNextRepeatWrite() => _store.failRepeatWrite = true;

  /// After the next removal, the first read of what the store holds of the
  /// loaded entries fails.
  void failMetadataReadAfterRemoval() =>
      _store.failMetadataReadAfterRemoval = true;

  /// After the next add, the first [times] reads of what the store holds of
  /// the loaded entries fail.
  void failMetadataReadAfterAdd({int times = 1}) =>
      _store.failedMetadataReadsAfterAdd = times;

  /// The next read of a track other than the playing one fails.
  void failNextTitleRead() =>
      _store.failTrackReadExceptOf = state.queue.currentItemId;
}
