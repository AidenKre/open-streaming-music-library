// What the engine does after the plugin failed to play.
import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:just_audio/just_audio.dart' as ja;

import '../helpers/resting_audio_plugin.dart';

void main() {
  _needsSeedTests();
  _resetTests();
  _refusedStartTest();
}

/// The plugin as just_audio 0.10.5 plays on iOS: `play` does nothing while it
/// is `playing`, and a refused start leaves it `playing`.
class _Plugin extends RestingAudioPlugin {
  final errors = StreamController<ja.PlayerException>.broadcast(sync: true);
  final states = StreamController<ja.PlayerState>.broadcast(sync: true);
  final calls = <String>[];
  ja.ProcessingState processing = ja.ProcessingState.ready;
  bool refusesNextStart = false;
  bool interruptsNextLoad = false;
  bool _playing = false;

  @override
  bool get playing => _playing;
  @override
  ja.ProcessingState get processingState => processing;
  @override
  Stream<ja.PlayerException> get errorStream => errors.stream;
  @override
  Stream<ja.PlayerState> get playerStateStream => states.stream;

  void _set(bool playing) {
    _playing = playing;
    states.add(ja.PlayerState(playing, processing));
  }

  @override
  Future<Duration?> setAudioSources(
    List<ja.AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ja.ShuffleOrder? shuffleOrder,
  }) async {
    calls.add('load');
    if (interruptsNextLoad) {
      interruptsNextLoad = false;
      throw ja.PlayerInterruptedException('Loading interrupted');
    }
    return null;
  }

  @override
  Future<void> play() async {
    if (_playing) return;
    calls.add('play');
    _set(true);
    if (refusesNextStart) {
      refusesNextStart = false;
      throw PlatformException(code: 'cannot activate the session');
    }
  }

  @override
  Future<void> pause() async => _set(false);

  @override
  Future<void> stop() async {
    calls.add('stop');
    _set(false);
  }

  @override
  Future<void> setLoopMode(ja.LoopMode mode) async {}

  @override
  Future<void> dispose() async {
    await errors.close();
    await states.close();
  }
}

(JustAudioEngine, _Plugin) _engine() {
  final plugin = _Plugin();
  final engine = JustAudioEngine(plugin, streamBaseUrl: 'http://server');
  addTearDown(engine.dispose);
  return (engine, plugin);
}

Future<void> _seed(JustAudioEngine engine) async {
  await engine.setSeed([
    for (final (itemId, uuid) in [(2, 'a'), (1, 'b')])
      QueuePlaybackEntry(
        itemId: itemId,
        queueType: QueueItemTypes.main,
        canonicalPosition: 2 - itemId,
        playPosition: 2 - itemId,
        uuidId: uuid,
      ),
  ], currentItemId: 2);
  await pumpEventQueue();
}

void _needsSeedTests() {
  for (final (name, processing, needs) in [
    ('of the song that stops the plugin', ja.ProcessingState.idle, true),
    (
      'of the next song while this one plays on',
      ja.ProcessingState.ready,
      false,
    ),
  ]) {
    test('a failure $name ${needs ? 'asks' : 'does not ask'} for a new '
        'seed', () async {
      final (engine, plugin) = _engine();
      await _seed(engine);
      expect(engine.needsSeed, isFalse);

      plugin.processing = processing;
      plugin.errors.add(ja.PlayerException(0, 'broken', needs ? 0 : 1));

      expect(engine.needsSeed, needs);
    });
  }

  test('the report of a load that a newer one replaced is no failure of the '
      'song that loads', () async {
    final (engine, plugin) = _engine();
    final failures = <EngineSourceFailure>[];
    addTearDown(engine.sourceFailures.listen(failures.add).cancel);
    await _seed(engine);
    plugin.processing = ja.ProcessingState.loading;

    plugin.errors.add(ja.PlayerException(10000000, 'Connection aborted', 0));
    await pumpEventQueue();

    expect(engine.needsSeed, isFalse);
    expect(failures, isEmpty);
  });
}

void _resetTests() {
  test('the seed after a failure stops the plugin before it loads', () async {
    final (engine, plugin) = _engine();
    await _seed(engine);
    plugin.processing = ja.ProcessingState.idle;
    plugin.errors.add(ja.PlayerException(0, 'broken', 0));
    plugin.calls.clear();

    await _seed(engine);

    expect(plugin.calls, ['stop', 'load']);
    plugin.processing = ja.ProcessingState.ready;
    expect(engine.needsSeed, isFalse);
  });

  test(
    'a load that is tried again after a stop keeps the wish to play',
    () async {
      final (engine, plugin) = _engine();
      final transports = <EngineTransportState>[];
      engine.transportStateStream.listen(transports.add);
      await _seed(engine);
      await engine.play();
      await pumpEventQueue();
      plugin.calls.clear();

      plugin.interruptsNextLoad = true;
      final seeded = _seed(engine);
      await engine.play();
      await seeded;

      expect(plugin.calls, ['load', 'stop', 'load', 'play']);
      expect(transports.last.playing, isTrue);
    },
  );
}

void _refusedStartTest() {
  test('a refused start leaves the player paused, and the next Play is asked '
      'of the plugin again', () async {
    final (engine, plugin) = _engine();
    final transports = <EngineTransportState>[];
    final observations = <PlaybackObservation>[];
    engine.transportStateStream.listen(transports.add);
    engine.observations.listen(observations.add);
    await _seed(engine);
    plugin.refusesNextStart = true;

    await engine.play();
    await pumpEventQueue();

    expect(plugin.playing, isFalse);
    expect(transports.last.playing, isFalse);
    expect(observations.last.playing, isFalse);

    plugin.calls.clear();
    await engine.play();
    await pumpEventQueue();
    expect(plugin.calls, ['play']);
    expect(plugin.playing, isTrue);
  });
}
