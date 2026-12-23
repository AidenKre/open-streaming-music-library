import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/playback_engine.dart';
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
import 'library_fixture.dart';
import 'no_server_api.dart';
import 'run_async_until.dart';
import 'server_binding.dart';
import 'test_container.dart';
import 'test_database.dart';
import 'test_offline.dart';

/// Every draw is the lowest one, so a shuffle has an order that can be worked
/// out by hand: c d e becomes d e c.
class _LowestRandom implements Random {
  @override
  int nextInt(int max) => 0;

  @override
  double nextDouble() => 0;

  @override
  bool nextBool() => false;
}

/// The real queue player and its requests over an in-memory library, with a
/// fake engine. The track with the uuid `x` has the title `Track x`.
class RunningQueue {
  RunningQueue._(this.db);

  final AppDatabase db;
  final engine = FakePlaybackEngine();
  final clock = FakeClock();
  final _offline = TestOffline(false);
  final _downloaded = <String>{};
  final _tasks = <Future<void>>[];
  late final repo = QueueRepository(db);
  late final fixture = LibraryFixture(db);
  late final ProviderContainer container;

  static Future<RunningQueue> create(List<String> library) async {
    SharedPreferences.setMockInitialValues({});
    final db = testDatabase();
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
        audioSessionPortProvider.overrideWithValue(session),
        queueRandomProvider.overrideWithValue(_LowestRandom()),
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

  /// Runs [move] and waits until the player shows another entry.
  Future<void> moved(Future<void> Function() move) async {
    final from = state.queue.currentItemId;
    await waitForEmission<AudioState>(
      subscribe: (onValue) => container
          .listen(queuePlayerProvider, (_, state) => onValue(state))
          .close,
      matches: (state) => state.queue.currentItemId != from,
      trigger: move,
    );
    await settled();
  }

  Future<void> skipNext() => moved(player.skipNext);

  /// The current track plays to its end with nothing after it.
  Future<void> playToTheEnd() async {
    for (final report in const [
      EngineTransportState(true, EngineProcessingState.ready),
      EngineTransportState(false, EngineProcessingState.completed),
    ]) {
      await waitForEmission<AudioState>(
        subscribe: (onValue) => container
            .listen(queuePlayerProvider, (_, state) => onValue(state))
            .close,
        matches: (state) => state.playback.processing == report.processingState,
        trigger: () => engine.emitPlayerState(report),
      );
      await settled();
    }
  }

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
  Future<void> refuseRemovalOf(int itemId) => db.customStatement(
    'CREATE TRIGGER refuse_removal BEFORE DELETE ON queue_session_items '
    "WHEN OLD.item_id = $itemId BEGIN SELECT RAISE(ABORT, 'refused'); END",
  );

  Future<void> allowRemovals() =>
      db.customStatement('DROP TRIGGER refuse_removal');
}
