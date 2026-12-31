import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_service_bridge.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/now_playing_publisher.dart';
import 'package:frontend/playback/playback_wiring.dart';
import 'package:frontend/playback/queue_warm_listener.dart';
import 'package:frontend/providers/cover_art_cache_manager.dart';
import 'package:frontend/services/history/listen_recorder.dart';
import 'package:frontend/services/lastfm/lastfm_now_playing.dart';
import 'package:frontend/services/session_readiness.dart';
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/preview_harness.dart';
import '../helpers/recording_queue_player.dart';

late AudioServiceBridge _bridge;

/// OS media-session input: playbackWiringProvider connects the audio_service
/// bridge to the player; before that the input does nothing.
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _bridge = AudioServiceBridge();
  });

  _mediaSessionTests();
  _soundingPreviewTests();
  _observerTests();
}

ProviderContainer _scope(
  RecordingQueuePlayer player, {
  List<Override> overrides = const [],
}) {
  final c = ProviderContainer(
    overrides: [
      apiClientProvider.overrideWithValue(
        testApiClient(
          'http://localhost:8080',
          MockClient((_) async => fail('wiring tests make no requests')),
        ),
      ),
      audioServiceProvider.overrideWithValue(_bridge),
      coverArtCacheProvider.overrideWithValue(CoverArtCacheManager.noop()),
      queuePlayerProvider.overrideWith(() => player),
      ...overrides,
    ],
  );
  addTearDown(c.dispose);
  return c;
}

/// Binds the wiring in a scope whose session waits for [readiness] and whose
/// observers are fakes, unless a test builds its own.
ProviderContainer _observedScope(
  SessionReadiness readiness, {
  NowPlayingPublisher Function()? publisher,
  QueueWarmListener Function()? warmer,
  ListenRecorder Function()? recorder,
  List<Override> overrides = const [],
}) => _scope(
  RecordingQueuePlayer(),
  overrides: [
    sessionReadinessProvider.overrideWithValue(readiness),
    nowPlayingPublisherProvider.overrideWith(
      (ref) => publisher?.call() ?? _publisher(),
    ),
    queueWarmListenerProvider.overrideWith(
      (ref) => warmer?.call() ?? _NoWarm(),
    ),
    listenRecorderProvider.overrideWith(
      (ref) => recorder?.call() ?? _FakeRecorder(),
    ),
    ...overrides,
  ],
)..listen(playbackWiringProvider, (_, _) {});

NowPlayingPublisher _publisher() =>
    NowPlayingPublisher(_bridge, CoverArtCacheManager.noop());

void _mediaSessionTests() {
  Future<void> pressEverything() async {
    await _bridge.play();
    await _bridge.pause();
    await _bridge.skipToNext();
    await _bridge.skipToPrevious();
    await _bridge.seek(const Duration(seconds: 5));
    await _bridge.stop();
    await _bridge.click(MediaButton.media);
    await _bridge.click(MediaButton.next);
    await _bridge.click(MediaButton.previous);
  }

  test('callbacks before the wiring binds are no-ops', () async {
    final player = RecordingQueuePlayer();
    _scope(player);
    await pressEverything();
    expect(player.calls, isEmpty);
  });

  test('the media session reaches the player, with every click', () async {
    final player = RecordingQueuePlayer();
    _scope(player).listen(playbackWiringProvider, (_, _) {});
    await pressEverything();
    expect(player.calls, [
      'resume',
      'pause',
      'next',
      'previous',
      'seek 5000',
      'stop',
      'toggle',
      'next',
      'previous',
    ]);
  });

  test('a disposed scope unbinds; a newer scope keeps its binding', () async {
    final old = RecordingQueuePlayer();
    final fresh = RecordingQueuePlayer();
    final oldScope = _scope(old)..listen(playbackWiringProvider, (_, _) {});
    _scope(fresh).listen(playbackWiringProvider, (_, _) {});
    oldScope.dispose(); // a reset rebuilt the scope; the old one goes away
    await _bridge.play();
    expect(old.calls, isEmpty);
    expect(fresh.calls, ['resume']);
  });
}

const _upload = StagedUploadPreview('i1');

/// The wiring on [player] beside the real preview player.
PreviewHarness _wiredPreview(RecordingQueuePlayer player) {
  final preview = PreviewHarness(
    queue: player,
    overrides: [audioServiceProvider.overrideWithValue(_bridge)],
  );
  preview.container.listen(playbackWiringProvider, (_, _) {});
  return preview;
}

/// The wiring on [player] with a preview that sounds.
Future<PreviewHarness> _previewSounding(RecordingQueuePlayer player) async {
  final preview = _wiredPreview(player);
  await preview.startPlaying(() => unawaited(preview.player.play(_upload)));
  return preview;
}

void _soundingPreviewTests() {
  group('while a preview sounds', () {
    test('the headset button pauses it and the queue hears nothing; the next '
        'press is for the queue', () async {
      final player = RecordingQueuePlayer();
      final preview = await _previewSounding(player);

      await _bridge.click(MediaButton.media);

      expect(preview.engine.pauses, 1);
      expect(preview.playerState.status, PreviewStatus.paused);
      expect(player.calls, isEmpty);

      await _bridge.click(MediaButton.media);
      expect(player.calls, ['toggle']);
    });

    test('Pause from the system pauses it; Play, and a Pause after that, are '
        'for the queue', () async {
      final player = RecordingQueuePlayer();
      final preview = await _previewSounding(player);

      await _bridge.play();
      expect(player.calls, ['resume']);
      expect(preview.engine.pauses, 0);

      await _bridge.pause();
      expect(preview.engine.pauses, 1);
      expect(preview.playerState.status, PreviewStatus.paused);
      expect(player.calls, ['resume']);

      await _bridge.pause();
      expect(player.calls, ['resume', 'pause']);
    });

    test('the headset button pauses one that still loads; before it has the '
        'output, the press is for the queue', () async {
      final player = RecordingQueuePlayer();
      final preview = _wiredPreview(player);

      final loading = preview.startLoading(
        () => unawaited(preview.player.play(_upload)),
      );
      await _bridge.click(MediaButton.media);
      expect(player.calls, ['toggle']);

      await loading;
      await _bridge.click(MediaButton.media);
      expect(preview.playerState.status, PreviewStatus.paused);
      expect(player.calls, ['toggle']);
    });
  });
}

void _observerTests() {
  test('observers are kept alive from the session-ready signal on', () async {
    var publishers = 0;
    var warmers = 0;
    final readiness = SessionReadiness();
    _observedScope(
      readiness,
      publisher: () {
        publishers++;
        return _publisher();
      },
      warmer: () {
        warmers++;
        return _NoWarm();
      },
    );
    await pumpEventQueue();
    expect(
      (publishers, warmers),
      (0, 0),
      reason: 'nothing builds the playback model before the session',
    );
    readiness.markReady();
    await pumpEventQueue();
    expect((publishers, warmers), (1, 1));
  });

  // The Last.fm Now Playing observer is kept alive from the session-ready
  // signal on, like the other observers.
  test(
    'Last.fm Now Playing is kept alive from the session-ready signal on',
    () async {
      var builds = 0;
      final readiness = SessionReadiness();
      _observedScope(
        readiness,
        overrides: [
          lastfmNowPlayingProvider.overrideWith((ref) {
            builds++;
            return LastfmNowPlaying(ref);
          }),
          lastfmPlaybackSignalProvider.overrideWithValue((
            status: PlayerStatus.idle,
            itemId: null,
            trackUuid: null,
            atStart: false,
          )),
        ],
      );
      await pumpEventQueue();
      expect(builds, 0, reason: 'nothing before the session is ready');
      readiness.markReady();
      await pumpEventQueue();
      expect(builds, 1);
    },
  );

  test(
    'the listen recorder is built and started once the session is ready',
    () async {
      final recorder = _FakeRecorder();
      var builds = 0;
      final readiness = SessionReadiness();
      final c = _observedScope(
        readiness,
        recorder: () {
          builds++;
          return recorder;
        },
      );
      await pumpEventQueue();
      expect((builds, recorder.starts), (0, 0));
      readiness.markReady();
      await pumpEventQueue();
      expect((builds, recorder.starts), (1, 1));
      expect(c.exists(listenRecorderProvider), isTrue, reason: 'kept alive');
    },
  );
}

class _NoWarm implements QueueWarmListener {
  @override
  void update(AudioState state, String quality) {}
}

class _FakeRecorder implements ListenRecorder {
  int starts = 0;
  int checkpoints = 0;
  int quiesces = 0;
  @override
  Future<void> start() async => starts++;
  @override
  Future<void> checkpoint() async => checkpoints++;
  @override
  Future<void> appLifecycleChanged(AppLifecycleState state) async {}
  @override
  Future<void> quiesce() async => quiesces++;
  @override
  Future<void> get idle async {}
}
