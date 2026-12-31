import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/playback/audio_focus.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/playback/local_source_policy.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/preview_player.dart';
import 'package:frontend/playback/stream_uris.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:frontend/services/quality_presets.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/fake_audio_focus.dart'
    show FakeAudioSessionPort, FakeTimers, RelinquishingOwner;
import '../helpers/fake_preview_engine.dart';
import '../helpers/library_fixture.dart';
import '../helpers/preview_harness.dart' show PreviewHarness, previewOverrides;
import '../helpers/server_binding.dart' show FixedGate;
import '../helpers/test_container.dart';
import '../helpers/test_credentials.dart';
import '../helpers/test_database.dart';

FixedGate _gate({required bool allowed}) => allowed
    ? FixedGate(
        const BindingVerified(
          token: 'preview-bind',
          instanceId: 'preview-instance',
        ),
        allowsToken: true,
      )
    : FixedGate(const BindingIdle());

void main() {
  _libraryFileTests();
  _failsWhilePlayingTests();
  _appVolumeTests();
  _otherServerTests();
  group('preview sources', () {
    PreviewSourceUris uris({
      bool offline = false,
      bool allowed = true,
      String? token = 'mt',
      List<String>? asked,
    }) => PreviewSourceUris(
      baseUrl: 'http://srv:1/base',
      mediaToken: token,
      mayAttachToken: () async {
        asked?.add('asked');
        return allowed;
      },
      isOffline: () => offline,
    );

    test('a staged item previews through its media-token route', () async {
      final r = await uris().resolve(const StagedUploadPreview('i1'));
      expect(r.refusal, isNull);
      expect(
        r.uri.toString(),
        'http://srv:1/base/tracks/uploads/items/i1/preview?access_token=mt',
      );
    });

    test('a library track previews through its normal stream URL', () async {
      final r = await uris().resolve(const LibraryTrackPreview('t1'));
      expect(
        r.uri.toString(),
        'http://srv:1/base/tracks/t1/stream?access_token=mt',
      );
    });

    test('offline, preview needs a connection and asks nothing', () async {
      final asked = <String>[];
      final r = await uris(
        offline: true,
        asked: asked,
      ).resolve(const StagedUploadPreview('i1'));
      expect(r.uri, isNull);
      expect(r.refusal, PreviewStatus.needsConnection);
      expect(asked, isEmpty);
    });

    test('the token may not go to this server: unavailable, no URI', () async {
      final r = await uris(
        allowed: false,
      ).resolve(const LibraryTrackPreview('t1'));
      expect(r.uri, isNull);
      expect(r.refusal, PreviewStatus.unavailable);
    });

    test('no media token: unavailable', () async {
      final r = await uris(
        token: null,
      ).resolve(const StagedUploadPreview('i1'));
      expect(r.uri, isNull);
      expect(r.refusal, PreviewStatus.unavailable);
    });

    test('the staged URI builder keeps the base path', () {
      expect(
        buildStagedPreviewUri('http://h/x/', 'i', mediaToken: 'm').toString(),
        'http://h/x/tracks/uploads/items/i/preview?access_token=m',
      );
    });

    test('the scope provider asks the gate about the scope base URL', () async {
      final gate = _gate(allowed: true);
      final c = testContainer(
        api: testApiClient(
          'http://srv:1',
          MockClient((_) async => http.Response('', 500)),
        ),
        credentials: testCredentials,
        gate: gate,
      );
      final r = await c
          .read(previewSourceUrisProvider)
          .resolve(const StagedUploadPreview('i1'));
      expect(gate.asked, ['http://srv:1']);
      expect(
        r.uri?.queryParameters['access_token'],
        testCredentials.mediaToken,
      );
    });

    test('the scope provider reads the offline flag', () async {
      final gate = _gate(allowed: true);
      final c = testContainer(
        api: testApiClient(
          'http://srv:1',
          MockClient((_) async => http.Response('', 500)),
        ),
        credentials: testCredentials,
        gate: gate,
        offline: true,
      );
      final r = await c
          .read(previewSourceUrisProvider)
          .resolve(const LibraryTrackPreview('t1'));
      expect(r.refusal, PreviewStatus.needsConnection);
      expect(gate.asked, isEmpty);
    });

    // A failed server check is handled like offline (as playback does): the
    // preview needs a connection, not "unavailable".
    test('the scope provider: the server check failed reads as needs a '
        'connection', () async {
      final gate = _gate(allowed: false);
      final c = testContainer(
        api: testApiClient(
          'http://srv:1',
          MockClient((_) async => http.Response('', 500)),
        ),
        credentials: testCredentials,
        gate: gate,
        overrides: [streamsUnavailableProvider.overrideWithValue(() => true)],
      );
      final r = await c
          .read(previewSourceUrisProvider)
          .resolve(const LibraryTrackPreview('t1'));
      expect(r.refusal, PreviewStatus.needsConnection);
      expect(gate.asked, isEmpty);
    });
  });

  // A library-track preview streams at the quality the device's codec rule
  // gives (LocalSourcePolicy.streamQualityFor): "original" of a codec this
  // device cannot decode streams at the transcoded fallback, as the queue
  // plays it.
  group('a library preview follows the device codec rule', () {
    const noFlac = CodecSupport({AudioCodecFamily.mp3, AudioCodecFamily.aac});

    PreviewSourceUris uris({
      required CodecSupport codecs,
      String? codec,
      List<String>? looked,
      bool offline = false,
    }) => PreviewSourceUris(
      baseUrl: 'http://srv:1/base',
      mediaToken: 'mt',
      mayAttachToken: () async => true,
      isOffline: () => offline,
      localSources: LocalSourcePolicy(codecs: codecs),
      serverFileOf: (uuid) async {
        looked?.add(uuid);
        return (version: null, codec: codec);
      },
    );

    test('a codec the device cannot decode streams transcoded', () async {
      final looked = <String>[];
      final r = await uris(
        codecs: noFlac,
        codec: 'flac',
        looked: looked,
      ).resolve(const LibraryTrackPreview('t1'));
      expect(looked, ['t1']);
      expect(r.uri!.path, '/base/tracks/t1/stream');
      expect(r.uri!.queryParameters['quality'], transcodedFallbackQuality);
      expect(r.uri!.queryParameters['access_token'], 'mt');
    });

    test('a codec the device decodes streams the original', () async {
      final r = await uris(
        codecs: noFlac,
        codec: 'mp3',
      ).resolve(const LibraryTrackPreview('t1'));
      expect(
        r.uri.toString(),
        'http://srv:1/base/tracks/t1/stream?access_token=mt',
      );
    });

    test('an unknown codec streams the original (unknown is never '
        'unsupported)', () async {
      final r = await uris(
        codecs: noFlac,
        codec: null,
      ).resolve(const LibraryTrackPreview('t1'));
      expect(r.uri!.queryParameters.containsKey('quality'), isFalse);
    });

    test('a device whose codecs are unknown streams the original', () async {
      final r = await uris(
        codecs: const CodecSupport.unknown(),
        codec: 'flac',
      ).resolve(const LibraryTrackPreview('t1'));
      expect(r.uri!.queryParameters.containsKey('quality'), isFalse);
    });

    test('a staged item never asks for a track codec', () async {
      final looked = <String>[];
      final r = await uris(
        codecs: noFlac,
        codec: 'flac',
        looked: looked,
      ).resolve(const StagedUploadPreview('i1'));
      expect(looked, isEmpty);
      expect(
        r.uri.toString(),
        'http://srv:1/base/tracks/uploads/items/i1/preview?access_token=mt',
      );
    });

    test('a refused preview asks for nothing', () async {
      final looked = <String>[];
      final r = await uris(
        codecs: noFlac,
        codec: 'flac',
        looked: looked,
        offline: true,
      ).resolve(const LibraryTrackPreview('t1'));
      expect(r.refusal, PreviewStatus.needsConnection);
      expect(looked, isEmpty);
    });

    test(
      'a codec lookup that fails is an unknown codec: the original plays',
      () async {
        final r = await PreviewSourceUris(
          baseUrl: 'http://srv:1/base',
          mediaToken: 'mt',
          mayAttachToken: () async => true,
          isOffline: () => false,
          localSources: LocalSourcePolicy(codecs: noFlac),
          serverFileOf: (_) async => throw StateError('database closed'),
        ).resolve(const LibraryTrackPreview('t1'));
        expect(r.refusal, isNull);
        expect(
          r.uri.toString(),
          'http://srv:1/base/tracks/t1/stream?access_token=mt',
        );
      },
    );
  });

  group('PreviewPlayer', () {
    late FakeTimers timers;
    late AudioFocus focus;
    late RelinquishingOwner library;
    late List<FakePreviewEngine> engines;
    late bool offline;
    late bool allowed;
    Completer<void>? gate;

    setUp(() {
      timers = FakeTimers();
      focus = AudioFocus(_NoSession(), timer: timers.create);
      library = RelinquishingOwner('queue');
      focus.bind(AudioOutput.queue, library);
      engines = [];
      offline = false;
      allowed = true;
      gate = null;
    });

    tearDown(() => focus.dispose());

    ProviderContainer container() {
      final c = testContainer(
        overrides: previewOverrides(
          focus: focus,
          engines: engines,
          isOffline: () => offline,
          mayAttachToken: () async {
            await gate?.future;
            return allowed;
          },
        ),
      );
      c.listen(previewPlayerProvider, (_, _) {});
      return c;
    }

    PreviewPlayer player(ProviderContainer c) =>
        c.read(previewPlayerProvider.notifier);
    PreviewState state(ProviderContainer c) => c.read(previewPlayerProvider);

    /// Starts [source] and lets the library acknowledge; the load is left
    /// pending.
    Future<FakePreviewEngine> loading(
      ProviderContainer c, [
      PreviewSource source = const StagedUploadPreview('i1'),
    ]) async {
      unawaited(player(c).play(source));
      await pumpEventQueue();
      library.acknowledge();
      await pumpEventQueue();
      return engines.last;
    }

    Future<FakePreviewEngine> playing(ProviderContainer c) async {
      final engine = await loading(c);
      engine.finishLoad(const Duration(seconds: 30));
      await pumpEventQueue();
      engine.emit(
        const EngineTransportState(true, EngineProcessingState.ready),
      );
      await pumpEventQueue();
      return engine;
    }

    test('play asks the library to stop first, then loads and plays one '
        'source', () async {
      final c = container();
      unawaited(player(c).play(const StagedUploadPreview('i1')));
      await pumpEventQueue();
      expect(state(c).status, PreviewStatus.loading);
      expect(state(c).source, const StagedUploadPreview('i1'));
      expect(library.relinquishes, 1);
      expect(
        engines.expand((e) => e.loads),
        isEmpty,
        reason: 'nothing loads before the library acknowledged',
      );
      library.acknowledge();
      await pumpEventQueue();
      final engine = engines.single;
      expect(
        engine.loads.single.toString(),
        'http://srv:1/tracks/uploads/items/i1/preview?access_token=mt',
      );
      expect(engine.plays, 0);
      engine.finishLoad(const Duration(seconds: 30));
      await pumpEventQueue();
      expect(engine.plays, 1);
      expect(state(c).status, PreviewStatus.playing);
      expect(state(c).duration, const Duration(seconds: 30));
      expect(focus.holder, AudioOutput.preview);
    });

    test('a library that never acknowledges: nothing loads or plays', () async {
      final c = container();
      unawaited(player(c).play(const StagedUploadPreview('i1')));
      await pumpEventQueue();
      timers.fireAll();
      await pumpEventQueue();
      expect(state(c).status, PreviewStatus.failed);
      expect(engines.expand((e) => e.loads), isEmpty);
      expect(engines.fold<int>(0, (n, e) => n + e.plays), 0);
    });

    test(
      'offline: "needs a connection", and the library is not paused',
      () async {
        offline = true;
        final c = container();
        await player(c).play(const StagedUploadPreview('i1'));
        expect(state(c).status, PreviewStatus.needsConnection);
        expect(library.relinquishes, 0);
        expect(engines, isEmpty);
      },
    );

    test('the token may not go to this server: unavailable, library not '
        'paused', () async {
      allowed = false;
      final c = container();
      await player(c).play(const LibraryTrackPreview('t1'));
      expect(state(c).status, PreviewStatus.unavailable);
      expect(library.relinquishes, 0);
      expect(engines, isEmpty);
    });

    test('a new source supersedes a pending load', () async {
      final c = container();
      final engine = await loading(c);
      unawaited(player(c).play(const LibraryTrackPreview('t2')));
      await pumpEventQueue();
      expect(engine.stops, greaterThanOrEqualTo(1));
      engine.finishLoad(null); // the old load completes late
      await pumpEventQueue();
      expect(engine.plays, 0, reason: 'a superseded load never plays');
      engine.finishLoad(const Duration(seconds: 5));
      await pumpEventQueue();
      expect(engine.loads.last.path, '/tracks/t2/stream');
      expect(engine.plays, 1);
      expect(state(c).source, const LibraryTrackPreview('t2'));
      expect(state(c).status, PreviewStatus.playing);
    });

    test('a failed load reports failed and plays nothing', () async {
      final c = container();
      final engine = await loading(c);
      engine.failLoad();
      await pumpEventQueue();
      expect(state(c).status, PreviewStatus.failed);
      expect(engine.plays, 0);
    });

    test('a library play while preview loads stops preview; the late load '
        'never plays', () async {
      final c = container();
      final engine = await loading(c);
      final back = focus.beforePlay(AudioOutput.queue);
      await pumpEventQueue();
      expect(await back, isTrue);
      expect(focus.holder, AudioOutput.queue);
      expect(engine.stops, greaterThanOrEqualTo(1));
      expect(state(c).status, PreviewStatus.idle);
      engine.finishLoad(null);
      await pumpEventQueue();
      expect(engine.plays, 0);
    });

    test('a library play while preview is still resolving its source '
        'leaves preview idle, not loading for ever', () async {
      gate = Completer<void>();
      final c = container();
      unawaited(player(c).play(const StagedUploadPreview('i1')));
      await pumpEventQueue();
      expect(state(c).status, PreviewStatus.loading);
      final back = focus.beforePlay(AudioOutput.queue);
      await pumpEventQueue();
      expect(await back, isTrue);
      expect(state(c).status, PreviewStatus.idle);
      gate!.complete();
      await pumpEventQueue();
      expect(state(c).status, PreviewStatus.idle);
      expect(focus.holder, AudioOutput.queue);
      expect(engines.fold<int>(0, (n, e) => n + e.plays), 0);
    });

    test('a pause while preview is still resolving its source: the library '
        'is never asked to stop, and Resume starts the preview', () async {
      gate = Completer<void>();
      final c = container();
      unawaited(player(c).play(const StagedUploadPreview('i1')));
      await pumpEventQueue();
      expect(state(c).status, PreviewStatus.loading);
      await player(c).pause();
      expect(state(c).status, PreviewStatus.paused);
      gate!.complete();
      gate = null;
      await pumpEventQueue();
      expect(
        library.relinquishes,
        0,
        reason: 'a preview paused before it started never takes the output',
      );
      expect(focus.holder, isNot(AudioOutput.preview));
      expect(state(c).status, PreviewStatus.paused);
      expect(state(c).source, const StagedUploadPreview('i1'));
      expect(engines.expand((e) => e.loads), isEmpty);

      unawaited(player(c).resume());
      await pumpEventQueue();
      expect(library.relinquishes, 1, reason: 'now the preview is wanted');
      library.acknowledge();
      await pumpEventQueue();
      engines.single.finishLoad(const Duration(seconds: 30));
      await pumpEventQueue();
      expect(engines.single.plays, 1);
      expect(state(c).status, PreviewStatus.playing);
      expect(focus.holder, AudioOutput.preview);
    });

    // A preview the person paused or closed before it produced any sound never
    // leaves the music paused. The orders of the three events (hand-over asked,
    // hand-over granted, preview paused or closed) not covered by the test
    // above.
    group('a preview that never sounded gives the output back', () {
      const source = StagedUploadPreview('i1');

      /// The library holds the output (it is playing) before any preview.
      Future<ProviderContainer> libraryHolding() async {
        expect(await focus.beforePlay(AudioOutput.queue), isTrue);
        return container();
      }

      test('paused while it loads (asked, granted, paused): the library '
          'holds the output again and is told; the late load never plays; '
          'Resume asks for the output again', () async {
        final c = await libraryHolding();
        final engine = await loading(c);
        expect(focus.holder, AudioOutput.preview);
        await player(c).pause();
        expect(state(c).status, PreviewStatus.paused);
        expect(focus.holder, AudioOutput.queue);
        expect(focus.yieldedBy(AudioOutput.queue), isFalse);
        expect(library.returns, 1);
        engine.finishLoad(const Duration(seconds: 30));
        await pumpEventQueue();
        expect(engine.plays, 0);
        expect(state(c).status, PreviewStatus.paused);

        unawaited(player(c).resume());
        await pumpEventQueue();
        expect(library.relinquishes, 2, reason: 'a new hand-over');
        library.acknowledge();
        await pumpEventQueue();
        engines.last.finishLoad(const Duration(seconds: 30));
        await pumpEventQueue();
        expect(engines.last.plays, 1);
        expect(state(c).status, PreviewStatus.playing);
        expect(focus.holder, AudioOutput.preview);
        expect(library.returns, 1);
      });

      test('paused while the hand-over is pending (asked, paused, then the '
          'library acknowledges): the library keeps the output and is told; '
          'the preview shows paused, not a failure', () async {
        final c = await libraryHolding();
        unawaited(player(c).play(source));
        await pumpEventQueue();
        expect(library.relinquishes, 1);
        await player(c).pause();
        await pumpEventQueue();
        expect(focus.holder, AudioOutput.queue);
        expect(focus.yieldedBy(AudioOutput.queue), isFalse);
        expect(library.returns, 1);
        expect(state(c).status, PreviewStatus.paused);
        library.acknowledge(); // the late acknowledgement changes nothing
        await pumpEventQueue();
        expect(focus.holder, AudioOutput.queue);
        expect(state(c).status, PreviewStatus.paused);
        expect(engines.expand((e) => e.loads), isEmpty);
        expect(library.returns, 1);
      });

      test('closed while it loads: the library holds the output again and '
          'is told', () async {
        final c = await libraryHolding();
        final engine = await loading(c);
        await player(c).close();
        expect(focus.holder, AudioOutput.queue);
        expect(focus.yieldedBy(AudioOutput.queue), isFalse);
        expect(library.returns, 1);
        expect(engine.disposed, isTrue);
        expect(state(c).status, PreviewStatus.idle);
      });

      test('closed while the hand-over is pending: the library keeps the '
          'output and is told', () async {
        final c = await libraryHolding();
        unawaited(player(c).play(source));
        await pumpEventQueue();
        await player(c).close();
        library.acknowledge();
        await pumpEventQueue();
        expect(focus.holder, AudioOutput.queue);
        expect(focus.yieldedBy(AudioOutput.queue), isFalse);
        expect(library.returns, 1);
        expect(engines.expand((e) => e.loads), isEmpty);
      });

      // A preview that cannot load never sounds: the music is not left
      // paused for it until the page closes.
      test('its load fails after the hand-over: the library holds the output '
          'again and is told, while the preview shows the failure; closing '
          'it afterwards hands nothing back a second time; Play asks for '
          'the output again', () async {
        final c = await libraryHolding();
        final engine = await loading(c);
        expect(focus.holder, AudioOutput.preview);
        engine.failLoad();
        await pumpEventQueue();
        expect(state(c).status, PreviewStatus.failed);
        expect(state(c).source, source);
        expect(engine.plays, 0);
        expect(focus.holder, AudioOutput.queue);
        expect(focus.yieldedBy(AudioOutput.queue), isFalse);
        expect(library.returns, 1);

        unawaited(player(c).play(source));
        await pumpEventQueue();
        expect(library.relinquishes, 2, reason: 'a new hand-over');
        library.acknowledge();
        await pumpEventQueue();
        engines.last.finishLoad(const Duration(seconds: 30));
        await pumpEventQueue();
        expect(engines.last.plays, 1);
        expect(state(c).status, PreviewStatus.playing);
        expect(focus.holder, AudioOutput.preview);
        expect(library.returns, 1);
      });

      test('its load fails after the hand-over, then it is closed: the '
          'library is told once', () async {
        final c = await libraryHolding();
        final engine = await loading(c);
        engine.failLoad();
        await pumpEventQueue();
        await player(c).close();
        expect(library.returns, 1);
        expect(focus.holder, AudioOutput.queue);
        expect(state(c).status, PreviewStatus.idle);
      });

      test('a second preview, started after the first sounded, whose load '
          'fails: nothing is handed back (the library stays paused for the '
          'person to resume)', () async {
        final c = await libraryHolding();
        final engine = await playing(c);
        unawaited(player(c).play(const LibraryTrackPreview('t2')));
        await pumpEventQueue();
        expect(state(c).status, PreviewStatus.loading);
        engine.failLoad();
        await pumpEventQueue();
        expect(state(c).status, PreviewStatus.failed);
        expect(focus.holder, AudioOutput.preview);
        expect(library.returns, 0);
      });

      test('unplugged headphones while it loads, then the load fails: '
          'nothing is handed back', () async {
        final c = await libraryHolding();
        final engine = await loading(c);
        player(c).onBecameNoisy();
        await pumpEventQueue();
        engine.failLoad();
        await pumpEventQueue();
        expect(focus.holder, AudioOutput.preview);
        expect(library.returns, 0);
      });

      test('paused, then closed, after it sounded: nothing is handed back '
          '(the library stays paused for the person to resume)', () async {
        final c = await libraryHolding();
        await playing(c);
        await player(c).pause();
        expect(focus.holder, AudioOutput.preview);
        expect(library.returns, 0);
        await player(c).close();
        expect(focus.holder, isNull);
        expect(library.returns, 0);
        expect(focus.yieldedBy(AudioOutput.queue), isTrue);
      });

      test('a second preview started after the first sounded, paused while '
          'it loads: nothing is handed back', () async {
        final c = await libraryHolding();
        await playing(c);
        unawaited(player(c).play(const LibraryTrackPreview('t2')));
        await pumpEventQueue();
        expect(state(c).status, PreviewStatus.loading);
        await player(c).pause();
        expect(focus.holder, AudioOutput.preview);
        expect(library.returns, 0);
      });

      test('a new hand-over after an earlier preview sounded and the '
          'library took the output back: paused while it loads, it is '
          'handed back', () async {
        final c = await libraryHolding();
        final engine = await playing(c);
        final back = focus.beforePlay(AudioOutput.queue);
        await pumpEventQueue();
        engine.emit(
          const EngineTransportState(false, EngineProcessingState.idle),
        );
        expect(await back, isTrue);
        unawaited(player(c).play(const LibraryTrackPreview('t2')));
        await pumpEventQueue();
        library.acknowledge();
        await pumpEventQueue();
        expect(focus.holder, AudioOutput.preview);
        await player(c).pause();
        expect(focus.holder, AudioOutput.queue);
        expect(library.returns, 1);
      });

      test('an OS interruption while it loads pauses the preview and hands '
          'nothing back, nor does a pause or a close by the person '
          'afterwards', () async {
        final c = await libraryHolding();
        await loading(c);
        player(c).onInterruptionBegan();
        await pumpEventQueue();
        expect(state(c).status, PreviewStatus.paused);
        expect(focus.holder, AudioOutput.preview);
        expect(library.returns, 0);
        await player(c).pause();
        expect(focus.holder, AudioOutput.preview);
        await player(c).close();
        expect(library.returns, 0);
        expect(focus.holder, isNull);
      });

      test('unplugged headphones while it loads: nothing is handed back, '
          'nor by a close afterwards', () async {
        final c = await libraryHolding();
        await loading(c);
        player(c).onBecameNoisy();
        await pumpEventQueue();
        expect(state(c).status, PreviewStatus.paused);
        await player(c).close();
        expect(library.returns, 0);
        expect(focus.holder, isNull);
      });

      test('an OS interruption that ends with resume: the preview loads and '
          'plays, the library is not told anything', () async {
        final c = await libraryHolding();
        final engine = await loading(c);
        player(c).onInterruptionBegan();
        player(c).onInterruptionEnded(shouldResume: true);
        await pumpEventQueue();
        engine.finishLoad(null); // the first load, superseded
        engines.last.finishLoad(const Duration(seconds: 30));
        await pumpEventQueue();
        expect(state(c).status, PreviewStatus.playing);
        expect(focus.holder, AudioOutput.preview);
        expect(library.returns, 0);
        expect(library.relinquishes, 1);
      });
    });

    test('asked to give the output up while playing, preview stops and '
        'acknowledges once its engine reports not playing', () async {
      final c = container();
      final engine = await playing(c);
      bool? granted;
      unawaited(focus.beforePlay(AudioOutput.queue).then((g) => granted = g));
      await pumpEventQueue();
      expect(engine.stops, 1);
      expect(state(c).status, PreviewStatus.idle);
      expect(granted, isNull, reason: 'the engine still reports playing');
      engine.emit(
        const EngineTransportState(false, EngineProcessingState.idle),
      );
      await pumpEventQueue();
      expect(granted, isTrue);
    });

    test('pause and resume while holding the output', () async {
      final c = container();
      final engine = await playing(c);
      await player(c).pause();
      expect(engine.pauses, 1);
      expect(state(c).status, PreviewStatus.paused);
      await player(c).resume();
      expect(engine.plays, 2);
      expect(state(c).status, PreviewStatus.playing);
      expect(library.relinquishes, 1, reason: 'preview already holds');
    });

    test('resume after the library took the output back stops the library '
        'again and reloads the source', () async {
      final c = container();
      final engine = await playing(c);
      final back = focus.beforePlay(AudioOutput.queue);
      await pumpEventQueue();
      engine.emit(
        const EngineTransportState(false, EngineProcessingState.idle),
      );
      expect(await back, isTrue);
      unawaited(player(c).resume());
      await pumpEventQueue();
      expect(library.relinquishes, 2);
      library.acknowledge();
      await pumpEventQueue();
      final reloaded = engines.last;
      expect(reloaded.loads.last, engine.loads.first);
      reloaded.finishLoad(null);
      await pumpEventQueue();
      expect(state(c).status, PreviewStatus.playing);
      expect(focus.holder, AudioOutput.preview);
    });

    test('close stops, disposes the engine and gives the output up; the '
        'library is not resumed', () async {
      final c = container();
      final engine = await playing(c);
      await player(c).close();
      expect(engine.stops, greaterThanOrEqualTo(1));
      expect(engine.disposed, isTrue);
      expect(focus.holder, isNull);
      expect(library.relinquishes, 1);
      expect(library.calls, isEmpty);
      expect(state(c).status, PreviewStatus.idle);
      expect(state(c).source, isNull);
      expect(
        focus.yieldedBy(AudioOutput.queue),
        isTrue,
        reason: 'the library stays paused for the user to resume',
      );
    });

    test('a finished preview reports completed and keeps the output', () async {
      final c = container();
      final engine = await playing(c);
      engine.emit(
        const EngineTransportState(true, EngineProcessingState.completed),
      );
      await pumpEventQueue();
      expect(state(c).status, PreviewStatus.completed);
      expect(focus.holder, AudioOutput.preview);
    });

    test('quiesce closes admission at once, cancels the pending load, stops '
        'the engine and gives the output up', () async {
      final c = container();
      final engine = await loading(c);
      final quiescing = player(c).quiesce();
      unawaited(player(c).play(const LibraryTrackPreview('t9')));
      await quiescing;
      engine.finishLoad(null);
      await pumpEventQueue();
      expect(engines.fold<int>(0, (n, e) => n + e.plays), 0);
      expect(
        engines.expand((e) => e.loads),
        hasLength(1),
        reason: 'nothing admitted after quiesce',
      );
      expect(engine.disposed, isTrue);
      expect(focus.holder, isNull);
      expect(state(c).status, PreviewStatus.idle);
    });

    test('quiesced is terminal: play and resume do nothing; quiesce is '
        'idempotent', () async {
      final c = container();
      await player(c).quiesce();
      await player(c).quiesce();
      await player(c).play(const StagedUploadPreview('i1'));
      await player(c).resume();
      expect(engines, isEmpty);
      expect(library.relinquishes, 0);
    });

    test('quiesce while the library has not yet acknowledged: no late audio, '
        'and the library can still take the output', () async {
      final c = container();
      unawaited(player(c).play(const StagedUploadPreview('i1')));
      await pumpEventQueue();
      await player(c).quiesce();
      library.acknowledge();
      await pumpEventQueue();
      expect(engines.fold<int>(0, (n, e) => n + e.plays), 0);
      expect(engines.expand((e) => e.loads), isEmpty);
      final back = focus.beforePlay(AudioOutput.queue);
      await pumpEventQueue();
      expect(await back, isTrue);
    });

    test('replaying a finished preview reloads it (a finished plugin '
        'ignores play)', () async {
      final c = container();
      final engine = await playing(c);
      engine.emit(
        const EngineTransportState(true, EngineProcessingState.completed),
      );
      await pumpEventQueue();
      unawaited(player(c).resume());
      await pumpEventQueue();
      final all = engines.expand((e) => e.loads).toList();
      expect(all, hasLength(2), reason: 'the source is loaded again');
      engines.last.finishLoad(null);
      await pumpEventQueue();
      expect(state(c).status, PreviewStatus.playing);
    });

    // The stop before a new load reports the old source's `completed`; that
    // must not strand the new preview.
    test('a preview of another item after a finished one plays', () async {
      final c = container();
      final engine = await playing(c);
      engine.emit(
        const EngineTransportState(true, EngineProcessingState.completed),
      );
      await pumpEventQueue();
      expect(state(c).status, PreviewStatus.completed);

      unawaited(player(c).play(const StagedUploadPreview('i2')));
      await pumpEventQueue();
      engines.last.finishLoad(null);
      await pumpEventQueue();
      expect(state(c).status, PreviewStatus.playing);
      expect(state(c).source, const StagedUploadPreview('i2'));
      expect(engines.last.plays, greaterThanOrEqualTo(2));
    });

    test('a finished preview still reports completed after a later '
        'one finishes too', () async {
      final c = container();
      final engine = await playing(c);
      engine.emit(
        const EngineTransportState(true, EngineProcessingState.completed),
      );
      await pumpEventQueue();
      unawaited(player(c).play(const StagedUploadPreview('i2')));
      await pumpEventQueue();
      engines.last.finishLoad(null);
      await pumpEventQueue();
      engines.last.emit(
        const EngineTransportState(true, EngineProcessingState.completed),
      );
      await pumpEventQueue();
      expect(state(c).status, PreviewStatus.completed);
    });

    test('close while the library has not yet acknowledged leaves '
        'preview without the output', () async {
      final c = container();
      unawaited(player(c).play(const StagedUploadPreview('i1')));
      await pumpEventQueue();
      await player(c).close();
      library.acknowledge();
      await pumpEventQueue();
      expect(focus.holder, isNot(AudioOutput.preview));
      expect(engines.expand((e) => e.loads), isEmpty);
    });

    test('dispose cancels a pending load and releases the output', () async {
      final c = container();
      final engine = await loading(c);
      c.dispose();
      engine.finishLoad(null);
      await pumpEventQueue();
      expect(engine.plays, 0);
      expect(engine.disposed, isTrue);
      expect(focus.holder, isNull);
    });
  });
  group('PreviewPlayer as the focus owner: interruptions and noisy '
      'output', () {
    late FakeAudioSessionPort port;
    late AudioFocus focus;
    late RelinquishingOwner library;
    late List<FakePreviewEngine> engines;

    setUp(() {
      port = FakeAudioSessionPort();
      focus = AudioFocus(port, timer: FakeTimers().create);
      library = RelinquishingOwner('queue');
      focus.bind(AudioOutput.queue, library);
      engines = [];
    });

    tearDown(() async {
      focus.dispose();
      await port.controller.close();
    });

    Future<(ProviderContainer, PreviewPlayer, FakePreviewEngine)>
    playing() async {
      final c = testContainer(
        overrides: previewOverrides(focus: focus, engines: engines),
      );
      c.listen(previewPlayerProvider, (_, _) {});
      final player = c.read(previewPlayerProvider.notifier);
      unawaited(player.play(const StagedUploadPreview('i1')));
      await pumpEventQueue();
      library.acknowledge();
      await pumpEventQueue();
      engines.single.finishLoad(null);
      await pumpEventQueue();
      expect(c.read(previewPlayerProvider).status, PreviewStatus.playing);
      return (c, player, engines.single);
    }

    Future<void> emit(AudioSessionEvent event) async {
      port.emit(event);
      await pumpEventQueue();
    }

    test('an interruption pauses preview and its end resumes it; the library '
        'hears nothing and is never resumed', () async {
      final (c, _, engine) = await playing();
      await emit(const AudioInterruptionBegan(AudioInterruptionKind.pause));
      expect(engine.pauses, 1);
      expect(c.read(previewPlayerProvider).status, PreviewStatus.paused);
      await emit(const AudioInterruptionEnded(AudioInterruptionKind.pause));
      expect(engine.plays, 2);
      expect(c.read(previewPlayerProvider).status, PreviewStatus.playing);
      expect(library.calls, isEmpty);
      expect(library.relinquishes, 1, reason: 'asked once, at preview start');
      expect(focus.holder, AudioOutput.preview);
    });

    test('a user pause during an interruption is never undone', () async {
      final (_, player, engine) = await playing();
      await emit(const AudioInterruptionBegan(AudioInterruptionKind.pause));
      await player.pause();
      await emit(const AudioInterruptionEnded(AudioInterruptionKind.pause));
      expect(engine.plays, 1);
    });

    test('an interruption whose end may not resume stays paused', () async {
      final (c, _, engine) = await playing();
      await emit(const AudioInterruptionBegan(AudioInterruptionKind.unknown));
      await emit(const AudioInterruptionEnded(AudioInterruptionKind.unknown));
      expect(engine.plays, 1);
      expect(c.read(previewPlayerProvider).status, PreviewStatus.paused);
    });

    test('an interruption of paused preview does not start it', () async {
      final (_, player, engine) = await playing();
      await player.pause();
      await emit(const AudioInterruptionBegan(AudioInterruptionKind.pause));
      await emit(const AudioInterruptionEnded(AudioInterruptionKind.pause));
      expect(engine.plays, 1);
    });

    test('unplugged headphones pause preview; a later interruption end does '
        'not resume it', () async {
      final (c, _, engine) = await playing();
      await emit(const AudioInterruptionBegan(AudioInterruptionKind.pause));
      await emit(const AudioBecameNoisy());
      await emit(const AudioInterruptionEnded(AudioInterruptionKind.pause));
      expect(engine.plays, 1);
      expect(c.read(previewPlayerProvider).status, PreviewStatus.paused);
      expect(library.calls, isEmpty);
    });

    test('a library take-back during an interruption: its end resumes '
        'neither preview nor (through preview) the library', () async {
      final (_, _, engine) = await playing();
      await emit(const AudioInterruptionBegan(AudioInterruptionKind.pause));
      expect(await focus.beforePlay(AudioOutput.queue), isTrue);
      await emit(const AudioInterruptionEnded(AudioInterruptionKind.pause));
      expect(engine.plays, 1, reason: 'preview gave the output away');
      expect(focus.holder, AudioOutput.queue);
    });
  });
  group('the preview player is a reset quiesce participant', () {
    test('it runs after the listen recorder and before history', () {
      final c = testContainer();
      // Only this participant's place; the full list is pinned once, in
      // local_reset_service_test.dart.
      expect([
        for (final q in c.read(localQuiescablesProvider)) q.quiesceName,
      ], containsAllInOrder(['listens', 'preview', 'history']));
    });

    test('quiescing never builds a preview player', () async {
      final c = testContainer();
      final preview = c
          .read(localQuiescablesProvider)
          .singleWhere((q) => q.quiesceName == 'preview');
      await preview.quiesce();
      expect(c.exists(previewPlayerProvider), isFalse);
    });

    test('quiescing a live preview player silences it', () async {
      final focus = AudioFocus(_NoSession(), timer: FakeTimers().create);
      addTearDown(focus.dispose);
      final engines = <FakePreviewEngine>[];
      final c = testContainer(
        overrides: previewOverrides(focus: focus, engines: engines),
      );
      c.listen(previewPlayerProvider, (_, _) {});
      final player = c.read(previewPlayerProvider.notifier);
      unawaited(player.play(const StagedUploadPreview('i1')));
      await pumpEventQueue();
      engines.single.finishLoad(null);
      await pumpEventQueue();
      expect(engines.single.plays, 1);
      await c
          .read(localQuiescablesProvider)
          .singleWhere((q) => q.quiesceName == 'preview')
          .quiesce();
      expect(engines.single.stops, greaterThanOrEqualTo(1));
      expect(focus.holder, isNull);
      await player.play(const StagedUploadPreview('i2'));
      expect(engines, hasLength(1), reason: 'quiesced is terminal');
    });
  });
}

class _NoSession implements AudioSessionPort {
  @override
  Stream<AudioSessionEvent> get events => const Stream.empty();
}

void _libraryFileTests() {
  test('the address of a library track names the version of its file and '
      'follows its codec', () async {
    final db = testDatabase();
    await LibraryFixture(db).insertSingles(['t2', 't1']);
    await db.raiseServerFile('t1', (version: 2, codec: 'flac'));
    await db.raiseServerFile('t2', (version: 7, codec: 'mp3'));
    final uris = testContainer(
      db: db,
      api: testApiClient(
        'http://srv:1',
        MockClient((_) async => http.Response('', 500)),
      ),
      credentials: testCredentials,
      gate: _gate(allowed: true),
      overrides: [
        codecSupportProvider.overrideWithValue(
          const CodecSupport({AudioCodecFamily.mp3, AudioCodecFamily.aac}),
        ),
      ],
    ).read(previewSourceUrisProvider);

    for (final (uuid, version, quality) in [
      ('t1', '2', transcodedFallbackQuality),
      ('t2', '7', null),
      ('not-synced', null, null),
    ]) {
      final address = (await uris.resolve(LibraryTrackPreview(uuid))).uri!;
      expect(address.pathSegments[1], uuid);
      expect(address.queryParameters['v'], version, reason: uuid);
      expect(address.queryParameters['quality'], quality, reason: uuid);
    }
  });
}

void _failsWhilePlayingTests() {
  const broken = EngineTransportState(true, EngineProcessingState.idle);
  const track = LibraryTrackPreview('t1');

  for (final paused in [false, true]) {
    test('a preview whose file cannot be read on while it is '
        '${paused ? 'paused' : 'playing'} says that it could not play, and is '
        'loaded anew when it is played again', () async {
      final preview = PreviewHarness();
      await preview.startLoading(() => unawaited(preview.player.play(track)));
      // Not loaded yet: the player is idle until then.
      preview.engine.emit(broken);
      await pumpEventQueue();
      preview.engine.finishLoad(const Duration(minutes: 3));
      await preview.until(PreviewStatus.playing);
      preview.engine.emitPosition(const Duration(seconds: 20));
      if (paused) await preview.player.pause();

      preview.engine.emit(broken);
      await pumpEventQueue();
      expect(preview.playerState.source, track);
      expect(preview.playerState.status, PreviewStatus.failed);
      expect(preview.playerState.position, isNull);

      await preview.startPlaying(() => unawaited(preview.player.resume()));
      expect(preview.engine.loads, hasLength(2));
      expect(preview.engine.seeks, isEmpty);

      // Paused before it is loaded: idle is no failure then either.
      await preview.startLoading(() => unawaited(preview.player.play(track)));
      await preview.player.pause();
      preview.engine.emit(broken);
      await pumpEventQueue();
      expect(preview.playerState.status, PreviewStatus.paused);
    });
  }
}

void _appVolumeTests() {
  group('the volume of a preview', () {
    AudioState at(double volume) =>
        AudioState(playback: PlaybackSlice(volume: volume));
    const source = StagedUploadPreview('i1');

    test('a preview starts at the volume of the app', () async {
      final preview = PreviewHarness();
      preview.container.read(queuePlayerProvider);
      preview.queue.report(at(0.2));

      await preview.startPlaying(() => unawaited(preview.player.play(source)));

      expect(preview.engine.volumes, [0.2]);
    });

    test('a preview follows the slider, and the next one starts where it '
        'stands then', () async {
      final preview = PreviewHarness();
      await preview.startPlaying(() => unawaited(preview.player.play(source)));
      final first = preview.engine;
      preview.container.read(queuePlayerProvider);

      preview.queue.report(at(0.7));
      await preview.container.pump();
      expect(first.volumes, [1.0, 0.7]);

      await preview.player.close();
      preview.queue.report(at(0.4));
      await preview.container.pump();
      await preview.startPlaying(() => unawaited(preview.player.play(source)));

      expect(preview.engine.volumes, [0.4]);
      expect(first.volumes, [1.0, 0.7], reason: 'it is gone');
    });
  });
}

void _otherServerTests() {
  group('another server at the address', () {
    test('a paused preview is closed, and Resume reads nothing with the old '
        'address; a check that only failed closes nothing', () async {
      final preview = PreviewHarness();
      await preview.startPlaying(
        () => unawaited(preview.player.play(const LibraryTrackPreview('t1'))),
      );
      await preview.player.pause();

      preview.gate.announce(const BindingUnverified('no answer'));
      await preview.container.pump();
      expect(preview.playerState.status, PreviewStatus.paused);

      preview.gate.announce(
        const BindingDifferentServer(
          boundInstanceId: 'a',
          serverInstanceId: 'b',
        ),
      );
      await preview.until(PreviewStatus.idle);
      expect(preview.playerState.source, isNull);
      expect(preview.engine.disposed, isTrue);

      await preview.player.resume();
      expect(preview.engines.expand((e) => e.loads), hasLength(1));
    });
  });
}
