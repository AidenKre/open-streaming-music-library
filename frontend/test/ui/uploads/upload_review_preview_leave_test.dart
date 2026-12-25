// Music playing, Play preview on the upload review page, leave the page
// while the preview still loads: the music must not stay paused. The real
// page, the real review and preview
// controllers, the real PreviewPlayer, AudioFocus and QueuePlayer; fakes only
// below them (the two engines, the review model, the audio session).
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show ProviderListenable;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_focus.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_service_bridge.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/preview_player.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/session_readiness.dart';
import 'package:frontend/services/uploads/upload_duplicate_decisions.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_review.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:frontend/ui/preview_controller.dart';
import 'package:frontend/ui/uploads/upload_review_controller.dart';
import 'package:frontend/ui/uploads/upload_review_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/duplicate_check_fixtures.dart' show reviewItem;
import '../../helpers/fake_audio_focus.dart'
    show FakeAudioSessionPort, FakeTimers;
import '../../helpers/fake_clock.dart';
import '../../helpers/fake_playback_engine.dart';
import '../../helpers/fake_preview_engine.dart' show FakePreviewEngine;
import '../../helpers/library_fixture.dart';
import '../../helpers/no_server_api.dart';
import '../../helpers/playback_submit.dart';
import '../../helpers/run_async_until.dart' show waitForEmission, withinTime;
import '../../helpers/server_binding.dart';
import '../../helpers/stub_track_sync.dart';
import '../../helpers/test_container.dart';
import '../../helpers/test_database.dart';
import '../../helpers/test_offline.dart';
import '../browse_harness.dart';
import '../fake_uploads_controls.dart';

UploadItem _item(String uuid, {int index = 0}) => reviewItem(
  uuid,
  index: index,
  detected: {
    'v': 1,
    'tags': {'title': 'Title of $uuid', 'artist': null},
  },
);

class _Review implements UploadReview {
  final snap = [_item('u1', index: 0), _item('u2', index: 1)];

  @override
  Future<List<UploadItem>> snapshot(
    String batchUuid, {
    Set<String> keep = const {},
  }) async => [...snap];

  @override
  Future<UploadItem> item(String itemUuid) async =>
      snap.firstWhere((i) => i.itemUuid == itemUuid);

  /// When set, the next read of an item's draft waits for it (a slow
  /// local read).
  Completer<void>? draftGate;

  /// Completed when a read held by [draftGate] begins.
  Completer<void>? draftEntered;

  @override
  Future<MetadataEdit> draftOf(String itemUuid) async {
    final gate = draftGate;
    draftGate = null;
    if (gate != null) draftEntered?.complete();
    await gate?.future;
    return const MetadataEdit.empty();
  }

  @override
  Future<void> saveDraft(String itemUuid, MetadataEdit edit) async {}

  @override
  Set<DuplicateGroup> chosenDuplicates(UploadItem item) => const {};

  @override
  Future<List<String>> suggestions(String key, String query) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Home extends StatelessWidget {
  const _Home();
  @override
  Widget build(BuildContext context) => Scaffold(
    body: TextButton(
      onPressed: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              const UploadReviewPage(batchUuid: 'b-1', startAt: 'u1'),
        ),
      ),
      child: const Text('open review'),
    ),
  );
}

class _Bridge extends AudioServiceBridge {}

/// Signals each pause() the library is asked for, then pauses as the engine
/// it is mixed into does.
mixin _PauseEntry on FakePlaybackEngine {
  Completer<void>? pauseEntered;

  @override
  Future<void> pause() {
    final entered = pauseEntered;
    if (entered != null && !entered.isCompleted) entered.complete();
    return super.pause();
  }
}

class _Library = FakePlaybackEngine with _PauseEntry;

class _LateReportLibrary = LateReportEngine with _PauseEntry;

/// A preview engine that signals each load it is asked for.
class _Preview extends FakePreviewEngine {
  _Preview(this._entered);
  final void Function() _entered;

  @override
  Future<Duration?> load(Uri uri) {
    _entered();
    return super.load(uri);
  }
}

/// The real preview controller, keeping every play and close future.
class _ObservedPreviewController extends PreviewController {
  _ObservedPreviewController(super.ref);
  final plays = <Future<void>>[];
  final closes = <Future<void>>[];

  @override
  Future<void> playStaged(String itemUuid) {
    final play = super.playStaged(itemUuid);
    plays.add(play);
    return play;
  }

  @override
  Future<void> close() {
    final close = super.close();
    closes.add(close);
    return close;
  }
}

/// The real review controller, keeping its start and next futures and
/// signalling its disposal.
class _ObservedReviewController extends UploadReviewController {
  _ObservedReviewController(super.ref);
  Future<void>? started;
  final nexts = <Future<void>>[];
  final disposed = Completer<void>();

  @override
  Future<void> start(
    String batchUuid, {
    String? startAt,
    List<String> moreBatches = const [],
    String? runId,
  }) => started = super.start(
    batchUuid,
    startAt: startAt,
    moreBatches: moreBatches,
    runId: runId,
  );

  @override
  Future<void> next() {
    final next = super.next();
    nexts.add(next);
    return next;
  }

  @override
  void dispose() {
    super.dispose();
    if (!disposed.isCompleted) disposed.complete();
  }
}

/// The first value of [provider] in [container] that [matches], listening
/// (with the current value) before [trigger] runs.
Future<T> _stateOf<T>(
  ProviderContainer container,
  ProviderListenable<T> provider,
  bool Function(T value) matches, {
  FutureOr<void> Function()? trigger,
}) => waitForEmission<T>(
  subscribe: (onValue) => container
      .listen<T>(provider, (_, v) => onValue(v), fireImmediately: true)
      .close,
  matches: matches,
  trigger: trigger,
);

void main() {
  late AppDatabase db;
  late BrowseHarness harness;
  late FakeAudioSessionPort sessionPort;
  late AudioFocus focus;
  late _PauseEntry library;
  late List<FakePreviewEngine> previews;
  late Completer<void> loadEntered;
  late Completer<void> pauseEntered;
  late _ObservedPreviewController preview;
  _ObservedReviewController? controller;
  late _Review review;
  late StreamController<List<UploadIntentRecord>> intents;
  late StreamController<int> downloads;
  late ProviderContainer container;

  late Directory directory;

  /// The zone outside fake time (the test's own).
  late Zone realZone;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('upload-review');
  });
  tearDownAll(() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    realZone = Zone.current;
    db = testDatabase(closeAtEnd: false);
    await seedTestBinding(db);
    harness = await BrowseHarness.create(db, directory: directory);
    sessionPort = FakeAudioSessionPort();
    focus = AudioFocus(sessionPort, timer: FakeTimers().create);
    previews = [];
    // Made here, outside fake time: completing them schedules their
    // listeners in the real zone, where runAsync can wait for them.
    loadEntered = Completer<void>();
    pauseEntered = Completer<void>();
    controller = null;
    review = _Review();
    intents = StreamController<List<UploadIntentRecord>>.broadcast();
    downloads = StreamController<int>.broadcast();
  });

  tearDown(() async {
    container.dispose();
    focus.dispose();
    await sessionPort.controller.close();
    await intents.close();
    await downloads.close();
    await harness.dispose();
    await db.close();
  });

  /// Waits for [work]: the fake-time work it is waiting on first (a frame),
  /// then, while it is still pending, the real zone's (the library player
  /// and the database run there); then a frame for what it set off. Work
  /// that never ends fails the test, named by [reason], after the
  /// wall-clock failure bound of [withinTime].
  Future<void> join(
    WidgetTester tester,
    Future<void> work, {
    String reason = 'the awaited work',
  }) async {
    var done = false;
    Object? error;
    StackTrace? stack;
    // Completed as [work] ends; made in the real zone, so runAsync sees it.
    final ended = realZone.run(Completer<void>.new);
    unawaited(
      work.then(
        (_) {
          done = true;
          ended.complete();
        },
        onError: (Object e, StackTrace s) {
          error = e;
          stack = s;
          done = true;
          ended.complete();
        },
      ),
    );
    await tester.pump();
    if (!done) {
      await tester.runAsync(() => withinTime(ended.future, reason: reason));
    }
    await tester.pump();
    if (error != null) Error.throwWithStackTrace(error!, stack!);
  }

  /// Music plays from the library (it holds the output), and the review
  /// page is open on its first item. With [lateReport] the library withholds
  /// its pause report.
  Future<void> musicPlayingOnReviewPage(
    WidgetTester tester, {
    bool lateReport = false,
  }) async {
    library = lateReport ? _LateReportLibrary() : _Library();
    library.pauseEntered = pauseEntered;
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    container = testContainer(
      db: db,
      api: noServerApi(),
      disposeAtEnd: false,
      overrides: [
        coverArtCacheProvider.overrideWithValue(CoverArtCacheManager.noop()),
        localCoverArtStoreProvider.overrideWithValue(harness.coverStore),
        downloadManagerProvider.overrideWithValue(harness.manager),
        offlineModeProvider.overrideWith(() => TestOffline(false)),
        trackSyncProvider.overrideWith(StubTrackSync.new),
        appInfoProvider.overrideWith((ref) async => defaultAppInfo()),
        conversionJobsProvider.overrideWith(EmptyConversionJobs.new),
        sessionReadinessProvider.overrideWithValue(
          SessionReadiness()..markReady(),
        ),
        clockProvider.overrideWithValue(FakeClock()),
        playbackEngineProvider.overrideWithValue(library),
        audioFocusProvider.overrideWithValue(focus),
        audioSessionPortProvider.overrideWithValue(sessionPort),
        audioServiceProvider.overrideWithValue(_Bridge()),
        downloadStatusVersionProvider.overrideWith((ref) => downloads.stream),
        uploadReviewProvider.overrideWithValue(review),
        uploadReviewIntentsProvider.overrideWithValue((_) => intents.stream),
        uploadsOverviewProvider.overrideWith(
          (ref) => fakeUploadsOverview(const []),
        ),
        libraryTrackProvider.overrideWith(
          (ref, uuid) => const Stream<TrackUI?>.empty(),
        ),
        previewSourceUrisProvider.overrideWithValue(
          PreviewSourceUris(
            baseUrl: 'http://srv:1',
            mediaToken: 'mt',
            mayAttachToken: () async => true,
            isOffline: () => false,
          ),
        ),
        previewEngineFactoryProvider.overrideWithValue(() {
          final e = _Preview(() {
            if (!loadEntered.isCompleted) loadEntered.complete();
          });
          previews.add(e);
          return e;
        }),
        previewControlsProvider.overrideWith(
          (ref) => preview = _ObservedPreviewController(ref),
        ),
        uploadReviewControllerFactoryProvider.overrideWith(
          (ref) =>
              () => controller = _ObservedReviewController(ref),
        ),
      ],
    );
    // The library player is built and started outside the test's fake time,
    // so its start-up work completes.
    await tester.runAsync(() async {
      container.listen(queuePlayerProvider, (_, _) {});
      final fixture = LibraryFixture(db);
      await fixture.insertSingles(['a', 'b']);
      await playFromTrackList(
        container,
        const ['a', 'b'],
        await fixture.track('a'),
        sourceType: 'test',
      );
      expect(await focus.beforePlay(AudioOutput.queue), isTrue);
      final playing = _stateOf<bool>(
        container,
        audioPlayWhenReadyProvider,
        (wants) => wants && container.read(currentTrackProvider)?.uuidId == 'a',
        trigger: () => library.emitPlayerState(
          const EngineTransportState(true, EngineProcessingState.ready),
        ),
      );
      await playing;
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: _Home()),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('open review'));
    await tester.pumpAndSettle();
    await join(tester, controller!.started!);
    expect(find.byType(UploadReviewPage), findsOneWidget);
    expect(
      container.read(audioPlayWhenReadyProvider),
      isTrue,
      reason: 'precondition: music plays',
    );
    expect(focus.holder, AudioOutput.queue);
  }

  /// The route is popped (Back); while the page animates out, [meanwhile]
  /// happens (in the app the hand-over and the preview's load complete
  /// within that time); then the page is gone. Only fake time passes while
  /// the page animates.
  Future<void> leaveThePage(
    WidgetTester tester, {
    Future<void> Function()? meanwhile,
  }) async {
    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      find.byType(UploadReviewPage),
      findsOneWidget,
      reason: 'precondition: the page is still animating out',
    );
    if (meanwhile != null) {
      await meanwhile();
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    await join(tester, controller!.disposed.future);
    await join(tester, Future.wait(preview.closes));
    expect(find.byType(UploadReviewPage), findsNothing);
    expect(tester.takeException(), isNull);
  }

  /// Taps Play preview and waits for the library's pause, then (unless
  /// [untilLoad] is false) for the preview's load.
  Future<void> playPreview(WidgetTester tester, {bool untilLoad = true}) async {
    await tester.tap(find.text('Play preview'));
    await join(tester, library.pauseEntered!.future);
    if (untilLoad) await join(tester, loadEntered.future);
  }

  /// Once the output was handed back to the library, waits for the library
  /// to want to play again (a library that was not handed the output is not
  /// waited for, and the checks below fail at once).
  Future<void> joinMusicResume(WidgetTester tester) async {
    if (focus.holder != AudioOutput.queue) return;
    await join(
      tester,
      _stateOf<bool>(container, audioPlayWhenReadyProvider, (wants) => wants),
      reason: 'the library plays again',
    );
  }

  /// Checks the music plays on as before, once its resume was joined.
  Future<void> expectMusicPlaysOn(
    WidgetTester tester, {
    required int playsBefore,
  }) async {
    await joinMusicResume(tester);
    expect(library.wantsPlaying, isTrue, reason: 'the music plays again');
    expect(library.playCalls, playsBefore + 1);
    expect(container.read(audioPlayWhenReadyProvider), isTrue);
    expect(container.read(currentTrackProvider)?.uuidId, 'a');
    expect(library.seekedItems, isEmpty, reason: 'same track, same position');
    expect(focus.holder, AudioOutput.queue);
    expect(
      previews.fold<int>(0, (n, e) => n + e.plays),
      0,
      reason: 'the preview never sounded',
    );
    expect(container.read(previewPlayerProvider).status, PreviewStatus.idle);
  }

  testWidgets('leaving while the preview loads, the hand-over granted: the '
      'music plays on, and the load that completes while the page animates '
      'out never sounds', (tester) async {
    await musicPlayingOnReviewPage(tester);
    final plays = library.playCalls;
    await playPreview(tester);
    expect(focus.holder, AudioOutput.preview, reason: 'precondition: granted');
    expect(library.wantsPlaying, isFalse, reason: 'the hand-over paused it');
    expect(container.read(previewPlayerProvider).status, PreviewStatus.loading);

    await leaveThePage(
      tester,
      meanwhile: () async {
        if (!previews.single.disposed) {
          previews.single.finishLoad(const Duration(seconds: 30));
        }
      },
    );
    await expectMusicPlaysOn(tester, playsBefore: plays);
    await teardownTree(tester);
  });

  testWidgets('leaving while the hand-over is asked and not yet granted: the '
      'music plays on, and neither the late acknowledgement nor a load ever '
      'makes the preview sound', (tester) async {
    await musicPlayingOnReviewPage(tester, lateReport: true);
    final plays = library.playCalls;
    await playPreview(tester, untilLoad: false);
    expect(library.pauseCalls, 1, reason: 'the library paused for it');
    expect(
      focus.holder,
      AudioOutput.queue,
      reason: 'precondition: not yet acknowledged',
    );
    expect(container.read(previewPlayerProvider).status, PreviewStatus.loading);

    await leaveThePage(
      tester,
      meanwhile: () async {
        // The pause's report arrives now, and then the preview's load
        // completes.
        if (!library.wantsPlaying) {
          library.emitPlayerState(
            const EngineTransportState(false, EngineProcessingState.ready),
          );
        }
        await tester.pump(const Duration(milliseconds: 20));
        for (final e in previews) {
          if (!e.disposed && e.loads.isNotEmpty) e.finishLoad(null);
        }
      },
    );
    await expectMusicPlaysOn(tester, playsBefore: plays);
    await teardownTree(tester);
  });

  testWidgets('going to the next item while the preview loads: the music '
      'plays on', (tester) async {
    await musicPlayingOnReviewPage(tester);
    final plays = library.playCalls;
    await playPreview(tester);
    expect(focus.holder, AudioOutput.preview, reason: 'precondition: granted');
    await tester.tap(find.text('Next'));
    await tester.pump();
    await join(tester, controller!.nexts.single);
    await join(tester, Future.wait(preview.closes));
    await tester.pumpAndSettle();
    await expectMusicPlaysOn(tester, playsBefore: plays);
    await teardownTree(tester);
  });

  // A preview that sounds while the next item is being read would leave the
  // music paused for good: once it has sounded, closing it hands nothing
  // back. So the preview is closed when the person asks to move on, before
  // the next item's draft is read.
  testWidgets('going to the next item while the preview loads, and its load '
      'completes while the next item is still being read: the preview never '
      'sounds and the music plays on', (tester) async {
    await musicPlayingOnReviewPage(tester);
    final plays = library.playCalls;
    await playPreview(tester);
    expect(focus.holder, AudioOutput.preview, reason: 'precondition: granted');
    final draft = review.draftGate = Completer<void>();
    final draftEntered = review.draftEntered = Completer<void>();
    addTearDown(() {
      if (!draft.isCompleted) draft.complete();
    });
    await tester.tap(find.text('Next'));
    await join(tester, draftEntered.future);
    expect(
      review.draftGate,
      isNull,
      reason: 'precondition: the next item\'s draft is being read',
    );
    previews.single.finishLoad(const Duration(seconds: 30));
    // The old preview's play ends while the draft is still held.
    await join(tester, Future.wait(preview.plays));
    draft.complete();
    await join(tester, controller!.nexts.single);
    await join(tester, Future.wait(preview.closes));
    await tester.pumpAndSettle();
    expect(
      find.text('2/2'),
      findsOneWidget,
      reason: 'precondition: the review moved to the next item',
    );
    await expectMusicPlaysOn(tester, playsBefore: plays);
    await teardownTree(tester);
  });

  testWidgets('the preview cannot load after the music was paused for it: '
      'the music plays on while the page stays open, and the page says the '
      'preview could not play', (tester) async {
    await musicPlayingOnReviewPage(tester);
    final plays = library.playCalls;
    await playPreview(tester);
    expect(focus.holder, AudioOutput.preview, reason: 'precondition: granted');
    expect(library.wantsPlaying, isFalse, reason: 'the hand-over paused it');
    previews.single.failLoad();
    await join(tester, preview.plays.single);
    await joinMusicResume(tester);
    expect(find.byType(UploadReviewPage), findsOneWidget);
    expect(find.text("Preview couldn't play"), findsOneWidget);
    expect(library.wantsPlaying, isTrue, reason: 'the music plays again');
    expect(library.playCalls, plays + 1);
    expect(container.read(audioPlayWhenReadyProvider), isTrue);
    expect(container.read(currentTrackProvider)?.uuidId, 'a');
    expect(library.seekedItems, isEmpty, reason: 'same track, same position');
    expect(focus.holder, AudioOutput.queue);
    expect(previews.single.plays, 0);
    await teardownTree(tester);
  });

  testWidgets('leaving after the preview sounded: the music stays paused '
      '(unchanged), and the preview stops at once, not when the page is gone', (
    tester,
  ) async {
    await musicPlayingOnReviewPage(tester);
    final plays = library.playCalls;
    await playPreview(tester);
    previews.single.finishLoad(const Duration(seconds: 30));
    await join(tester, preview.plays.single);
    expect(container.read(previewPlayerProvider).status, PreviewStatus.playing);
    expect(focus.holder, AudioOutput.preview);

    await tester.pageBack();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      find.byType(UploadReviewPage),
      findsOneWidget,
      reason: 'precondition: the page is still animating out',
    );
    expect(
      previews.single.disposed,
      isTrue,
      reason: 'stopped when the person left',
    );
    await tester.pumpAndSettle();
    await join(tester, controller!.disposed.future);
    await join(tester, Future.wait(preview.closes));
    expect(find.byType(UploadReviewPage), findsNothing);
    expect(tester.takeException(), isNull);
    expect(library.playCalls, plays);
    expect(container.read(audioPlayWhenReadyProvider), isFalse);
    final state = container.read(previewPlayerProvider);
    expect(state.status, PreviewStatus.idle);
    expect(state.source, isNull);
    expect(
      focus.holder,
      isNot(AudioOutput.preview),
      reason: 'the output is released',
    );
    await teardownTree(tester);
  });

  testWidgets('leaving after headphones were unplugged while it loaded: the '
      'music does not start', (tester) async {
    await musicPlayingOnReviewPage(tester);
    final plays = library.playCalls;
    await playPreview(tester);
    expect(focus.holder, AudioOutput.preview, reason: 'precondition: granted');
    await join(
      tester,
      _stateOf<PreviewState>(
        container,
        previewPlayerProvider,
        (s) => s.status != PreviewStatus.loading,
        trigger: () => sessionPort.emit(const AudioBecameNoisy()),
      ),
    );
    expect(
      focus.holder,
      AudioOutput.preview,
      reason: 'unplugged headphones keep the output',
    );
    await leaveThePage(tester);
    expect(library.playCalls, plays);
    expect(container.read(audioPlayWhenReadyProvider), isFalse);
    await teardownTree(tester);
  });
}
