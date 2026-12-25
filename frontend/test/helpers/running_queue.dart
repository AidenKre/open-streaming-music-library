import 'dart:async';

import 'package:drift/drift.dart' show QueryInterceptor, Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/failure_log.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_issue_bus.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/playback/playback_target_resolver.dart';
import 'package:frontend/playback/queue_player.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/services/session_readiness.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_audio_focus.dart' show FakeAudioSessionPort;
import 'fake_clock.dart';
import 'fake_playback_engine.dart';
import 'fixed_random.dart';
import 'library_fixture.dart';
import 'no_server_api.dart';
import 'queue_fixtures.dart';
import 'run_async_until.dart';
import 'server_binding.dart';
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
  void Function()? asNextWriteBegins;
  void Function()? asNextEntryIsRead;

  /// The tracks of every queue that was written, oldest first.
  final createdQueues = <String>[];

  /// Each is called once, as the rows of an edit have been written and its
  /// transaction is still open.
  final asEditsAreWritten = <void Function()>[];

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
    String repeatMode = 'off',
    bool shuffleEnabled = false,
    bool activate = true,
    List<int>? playOrder,
  }) {
    createdQueues.add(trackUuids.join());
    return super.createSessionFromExplicitList(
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

/// Tracks `f0` to `f59`: more than the engine is ever given ahead of the
/// playing one.
final sixtyTracks = [for (var i = 0; i < 60; i++) 'f$i'];

/// The real queue player and its requests over an in-memory library, with a
/// fake engine. The track with the uuid `x` has the title `Track x`.
class RunningQueue {
  RunningQueue._(this.db);

  final AppDatabase db;
  final engine = FakePlaybackEngine();
  final clock = FakeClock();
  final _offline = TestOffline(false);

  /// The lowest draws give a shuffle an order that can be worked out by hand:
  /// c d e becomes d e c.
  final _lowestDraws = FixedRandom(0);
  final _downloaded = <String>{};

  /// The error of every play or queue action that failed.
  final loggedErrors = <Object?>[];
  final _tasks = <Future<void>>[];
  late final _store = _QueueStore(db, random: _lowestDraws);
  QueueRepository get repo => _store;
  late final fixture = LibraryFixture(db);
  late final ProviderContainer container;

  static Future<RunningQueue> create(
    List<String> library, {
    QueryInterceptor? interceptor,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final db = testDatabase(interceptor: interceptor);
    await seedTestBinding(db);
    final queue = RunningQueue._(db);
    await queue.fixture.insertSingles(library);
    queue._open();
    await queue.settled();
    return queue;
  }

  void _open() {
    final session = FakeAudioSessionPort();
    addTearDown(session.controller.close);
    container = testContainer(
      db: db,
      api: noServerApi(),
      clock: clock,
      settings: const AppSettings(),
      overrides: [
        coverArtCacheProvider.overrideWithValue(CoverArtCacheManager.noop()),
        sessionReadinessProvider.overrideWithValue(
          SessionReadiness()..markReady(),
        ),
        offlineModeProvider.overrideWith(() => _offline),
        playbackEngineProvider.overrideWithValue(engine),
        failureLogProvider.overrideWithValue(
          (_, {name = '', error, stackTrace}) => loggedErrors.add(error),
        ),
        audioSessionPortProvider.overrideWithValue(session),
        queueRandomProvider.overrideWithValue(_lowestDraws),
        queueRepositoryProvider.overrideWithValue(repo),
        playbackTargetResolverProvider.overrideWithValue(
          PlaybackTargetResolver(
            repo,
            fileExists: (path) async => _downloaded.contains(path),
          ),
        ),
        queuePlayerProvider.overrideWith(
          () => QueuePlayer(onTask: (_, settled) => _tasks.add(settled)),
        ),
      ],
    );
    container.listen(queuePlayerProvider, (_, _) {});
  }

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

  /// Records a download of [uuid] whose file is there.
  Future<void> download(String uuid) async {
    final path = '/downloads/$uuid';
    _downloaded.add(path);
    await (db.update(db.tracks)..where((t) => t.uuidId.equals(uuid))).write(
      TracksCompanion(filePath: Value(path)),
    );
  }

  void goOffline() {
    container.read(offlineModeProvider);
    _offline.set(true);
  }

  Future<Accepted> submit(PlaybackRequest request) async {
    final outcome = await container
        .read(playbackRequestsProvider)
        .submit(request);
    await settled();
    return outcome as Accepted;
  }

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

  /// The current track plays to its end with nothing after it.
  Future<void> playToTheEnd() async {
    for (final report in const [
      EngineTransportState(true, EngineProcessingState.ready),
      EngineTransportState(false, EngineProcessingState.completed),
    ]) {
      await shownAfter(
        () => engine.emitPlayerState(report),
        (state) => state.playback.processing == report.processingState,
      );
    }
  }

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

  /// Makes the store refuse to delete the queue entry [itemId].
  Future<void> refuseRemovalOf(int itemId) => refuseQueueRemoval(db, itemId);

  Future<void> allowRemovals() => allowQueueRemovals(db);

  /// The next write of a play order fails.
  void failNextOrderWrite() => _store.failOrderWrite = true;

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
