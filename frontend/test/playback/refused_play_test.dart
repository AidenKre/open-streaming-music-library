import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:mocktail/mocktail.dart';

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

  Future<void> _play() async {
    if (playing) return;
    _flag(true);
    final activation = _activation;
    _activation = null;
    if (activation != null) await activation();
    started++;
  }

  void _flag(bool value) {
    playing = value;
    _states.add(ja.PlayerState(value, ja.ProcessingState.ready));
  }
}

const _paused = EngineTransportState(false, EngineProcessingState.ready);
const _playing = EngineTransportState(true, EngineProcessingState.ready);

void main() {
  group('library player', _libraryTests);
  group('preview player', _previewTests);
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
