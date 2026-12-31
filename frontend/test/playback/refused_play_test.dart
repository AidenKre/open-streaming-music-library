import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/audio_dependencies.dart';
import 'package:frontend/playback/audio_focus.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/preview_engine.dart';
import 'package:frontend/playback/preview_player.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:mocktail/mocktail.dart';

import '../helpers/fake_audio_focus.dart' show FakeAudioSessionPort, FakeTimers;
import '../helpers/fake_preview_engine.dart';
import '../helpers/test_container.dart';

class _MockPlayer extends Mock implements ja.AudioPlayer {}

/// just_audio's `playing` flag around an audio session that refuses: play()
/// turns it on at once, does nothing while it is on, and keeps it on when the
/// activation throws.
class _SessionPlayer {
  _SessionPlayer() {
    when(() => player.playing).thenAnswer((_) => playing);
    when(() => player.processingState).thenReturn(ja.ProcessingState.ready);
    when(() => player.position).thenReturn(Duration.zero);
    when(() => player.duration).thenReturn(null);
    when(() => player.speed).thenReturn(1.0);
    when(() => player.currentIndex).thenReturn(0);
    when(() => player.playerStateStream).thenAnswer((_) => _states.stream);
    when(() => player.positionStream).thenAnswer((_) => const Stream.empty());
    when(
      () => player.currentIndexStream,
    ).thenAnswer((_) => const Stream.empty());
    when(
      () => player.positionDiscontinuityStream,
    ).thenAnswer((_) => const Stream.empty());
    when(() => player.errorStream).thenAnswer((_) => const Stream.empty());
    when(player.play).thenAnswer((_) => _play());
    when(player.pause).thenAnswer((_) async {
      if (playing) _flag(false);
    });
    when(player.dispose).thenAnswer((_) async {});
    when(player.stop).thenAnswer((_) async {
      if (playing) _flag(false);
    });
    when(
      () => player.setUrl(any()),
    ).thenAnswer((_) async => const Duration(seconds: 30));
  }

  final player = _MockPlayer();
  final _states = StreamController<ja.PlayerState>.broadcast();
  bool playing = false;

  /// Plays that reached the platform, so sound came out.
  int started = 0;

  /// The activation the next play waits for; null: activated at once.
  Future<void> Function()? _activation;

  Completer<void> holdNextActivation() {
    final activation = Completer<void>();
    _activation = () => activation.future;
    return activation;
  }

  void refuseNextPlay() =>
      _activation = () async => throw PlatformException(code: '560557684');

  /// The session answers no: the plugin takes its flag back, without error.
  void revertNextPlay() => _activation = () async => _flag(false);

  Future<void> _play() async {
    if (playing) return;
    _flag(true);
    final activation = _activation;
    _activation = null;
    if (activation != null) await activation();
    if (playing) started++;
  }

  void _flag(bool value) {
    playing = value;
    _states.add(ja.PlayerState(value, ja.ProcessingState.ready));
  }
}

const _paused = EngineTransportState(false, EngineProcessingState.ready);
const _playing = EngineTransportState(true, EngineProcessingState.ready);

void main() {
  setUpAll(() => registerFallbackValue(Uri()));
  group('library player', _libraryTests);
  group('preview player', _previewTests);
  group('preview shown state', _previewStateTests);
}

void _libraryTests() {
  late _SessionPlayer session;
  late JustAudioEngine engine;
  late List<EngineTransportState> seen;

  setUp(() {
    session = _SessionPlayer();
    engine = JustAudioEngine(session.player, log: (_) {});
    seen = [];
    final sub = engine.transportStateStream.listen(seen.add);
    addTearDown(sub.cancel);
    addTearDown(engine.dispose);
  });

  Future<void> play() async {
    await engine.play();
    await pumpEventQueue();
  }

  test('a refused play leaves the player paused', () async {
    session.refuseNextPlay();
    await play();

    expect(seen.last, _paused);
    expect(session.playing, isFalse);
    expect(session.started, 0);
  });

  test('the next play after a refused one works', () async {
    session.refuseNextPlay();
    await play();
    await play();

    expect(session.started, 1);
    expect(session.playing, isTrue);
    expect(seen.last, _playing);
  });

  test('a second play asked while the first is being refused ends paused, '
      'and the next one works', () async {
    final activation = session.holdNextActivation();
    await play();
    await play();
    activation.completeError(PlatformException(code: 'refused'));
    await pumpEventQueue();

    expect(seen.last, _paused);
    expect(session.playing, isFalse);

    await play();
    expect(session.started, 1);
    expect(seen.last, _playing);
  });

  test('a refusal arriving after a pause and a new play leaves that play '
      'running', () async {
    final activation = session.holdNextActivation();
    await play();
    await engine.pause();
    await play();
    activation.completeError(PlatformException(code: 'refused'));
    await pumpEventQueue();

    expect(session.playing, isTrue);
    expect(seen.last, _playing);
  });

  test('a failing pause after a refused play still ends paused', () async {
    when(() => session.player.pause()).thenAnswer((_) async {
      throw PlatformException(code: 'stuck');
    });
    session.refuseNextPlay();
    await play();

    expect(seen.last, _paused);
  });
}

void _previewTests() {
  test(
    'a refused play is not shown as playing, and the next one works',
    () async {
      final session = _SessionPlayer();
      final engine = JustAudioPreviewEngine(session.player, log: (_) {});
      final seen = <EngineTransportState>[];
      final sub = engine.transportStates.listen(seen.add);
      addTearDown(sub.cancel);
      addTearDown(engine.dispose);

      session.refuseNextPlay();
      await engine.play();
      await pumpEventQueue();
      expect(seen.last, _paused);

      await engine.play();
      await pumpEventQueue();
      expect(session.started, 1);
      expect(seen.last, _playing);
    },
  );
}

/// A preview player over [engine] that may always send its token.
ProviderContainer _previewContainer(
  AudioFocus focus,
  PreviewEngine Function() engine,
) {
  final container = testContainer(
    overrides: [
      audioFocusProvider.overrideWithValue(focus),
      previewSourceUrisProvider.overrideWithValue(
        PreviewSourceUris(
          baseUrl: 'http://srv:1',
          mediaToken: 'mt',
          mayAttachToken: () async => true,
          isOffline: () => false,
        ),
      ),
      previewEngineFactoryProvider.overrideWithValue(engine),
    ],
  );
  container.listen(previewPlayerProvider, (_, _) {});
  return container;
}

void _previewStateTests() {
  late _SessionPlayer session;
  late AudioFocus focus;
  late ProviderContainer container;

  PreviewState shown() => container.read(previewPlayerProvider);
  PreviewPlayer preview() => container.read(previewPlayerProvider.notifier);

  Future<void> run(Future<void> Function() command) async {
    unawaited(command());
    await pumpEventQueue();
  }

  Future<void> play() =>
      run(() => preview().play(const StagedUploadPreview('i1')));

  setUp(() {
    session = _SessionPlayer();
    final port = FakeAudioSessionPort();
    focus = AudioFocus(port, timer: FakeTimers().create);
    addTearDown(port.controller.close);
    addTearDown(focus.dispose);
    container = _previewContainer(
      focus,
      () => JustAudioPreviewEngine(session.player, log: (_) {}),
    );
  });

  for (final (name, refuse) in [
    ('throws', () => session.refuseNextPlay()),
    ('takes its flag back', () => session.revertNextPlay()),
  ]) {
    test('a refused play where the plugin $name is shown paused, and resume '
        'plays it', () async {
      refuse();
      await play();

      expect(shown().status, PreviewStatus.paused);
      expect(shown().source, const StagedUploadPreview('i1'));
      expect(shown().duration, const Duration(seconds: 30));

      await run(preview().resume);

      expect(session.started, 1);
      expect(shown().status, PreviewStatus.playing);
    });
  }

  test('another preview started over a playing one plays', () async {
    await play();
    await run(() => preview().play(const StagedUploadPreview('i2')));

    expect(shown().source, const StagedUploadPreview('i2'));
    expect(shown().status, PreviewStatus.playing);
    expect(session.playing, isTrue);
    expect(session.started, 2);
  });

  test('a not-playing report that arrives after the load, before any playing '
      'one, leaves it shown as playing', () async {
    final engine = FakePreviewEngine();
    container = _previewContainer(focus, () => engine);
    await play();
    engine.finishLoad(const Duration(seconds: 30));
    await pumpEventQueue();

    engine.emit(_paused);
    await pumpEventQueue();

    expect(shown().status, PreviewStatus.playing);
  });
}
