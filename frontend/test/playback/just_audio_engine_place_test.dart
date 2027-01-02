// The place of a track whose stream has failed. The plugin then reports idle,
// and can give an older place with it.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:just_audio/just_audio.dart' as ja;

import '../helpers/playlist_audio_plugin.dart';
import '../helpers/queue_fixtures.dart';

const _minute = Duration(seconds: 60);

void main() {
  _failureTests();
  _movedOnTests();
}

class _Plugin extends PlaylistAudioPlugin {
  final states = StreamController<ja.PlayerState>.broadcast(sync: true);

  /// The place that each load starts at, oldest first.
  final starts = <Duration?>[];

  @override
  ja.ProcessingState processingState = ja.ProcessingState.ready;
  @override
  Stream<ja.PlayerState> get playerStateStream => states.stream;

  void report(ja.ProcessingState state) {
    processingState = state;
    states.add(ja.PlayerState(playing, state));
  }

  /// Reports idle at [place] and then the failure.
  void failAt(Duration place) {
    position = place;
    report(ja.ProcessingState.idle);
    tick(place);
    this.fail('the stream is gone');
  }

  @override
  Future<Duration?> setAudioSources(
    List<ja.AudioSource> audioSources, {
    bool preload = true,
    int? initialIndex,
    Duration? initialPosition,
    ja.ShuffleOrder? shuffleOrder,
  }) {
    starts.add(initialPosition);
    return super.setAudioSources(
      audioSources,
      initialIndex: initialIndex,
      initialPosition: initialPosition,
    );
  }
}

Future<void> _seed(JustAudioEngine engine, {Duration from = Duration.zero}) =>
    engine
        .setSeed(
          [playbackEntry(1), playbackEntry(2)],
          currentItemId: 1,
          initialPosition: from,
        )
        .then((_) => pumpEventQueue());

/// An engine that plays the first of two tracks, and the places it gives.
Future<(JustAudioEngine, _Plugin, List<Duration>)> _playing() async {
  final plugin = _Plugin();
  final engine = JustAudioEngine(plugin, streamBaseUrl: 'http://server:9');
  addTearDown(engine.dispose);
  final places = <Duration>[];
  addTearDown(engine.positionStream.listen(places.add).cancel);
  await _seed(engine);
  await engine.play();
  plugin.report(ja.ProcessingState.ready);
  await pumpEventQueue();
  return (engine, plugin, places);
}

void _failureTests() {
  for (final buffers in [false, true]) {
    test('when the plugin reports ${buffers ? 'buffering and then ' : ''}idle '
        'at 0 after a failure at 60 s, the place stays at 60 s', () async {
      final (engine, plugin, places) = await _playing();
      final observed = <PlaybackObservation>[];
      addTearDown(engine.observations.listen(observed.add).cancel);
      plugin.tick(_minute);
      if (buffers) plugin.report(ja.ProcessingState.buffering);

      plugin.failAt(Duration.zero);
      await pumpEventQueue();

      expect(engine.position, _minute);
      expect(places.last, _minute);
      expect(observed.last.position, _minute);
      await _seed(engine, from: engine.position);
      expect(plugin.starts.last, _minute);
    });
  }

  test('a load that fails leaves the place it was to start at', () async {
    final (engine, plugin, _) = await _playing();
    plugin.processingState = ja.ProcessingState.idle;

    await _seed(engine, from: _minute);

    expect(engine.position, _minute);
  });
}

void _movedOnTests() {
  const ten = Duration(seconds: 10);
  final moves = <String, (Duration, Future<void> Function(JustAudioEngine))>{
    'a seek': (ten, (engine) => engine.seek(ten)),
    'a move to another track': (
      Duration.zero,
      (engine) => engine.seekToItem(2),
    ),
    'a new seed': (ten, (engine) => _seed(engine, from: ten)),
  };
  for (final MapEntry(key: name, value: (place, move)) in moves.entries) {
    test('after $name, a failure does not bring back the place heard '
        'before', () async {
      final (engine, plugin, _) = await _playing();
      plugin.tick(_minute);

      await move(engine);
      await pumpEventQueue();
      plugin.failAt(Duration.zero);

      expect(engine.position, place);
    });
  }

  for (final (name, index) in [
    ('plays on to the next track', 1),
    ('starts the track over', 0),
  ]) {
    test('after the plugin $name, a failure does not bring back the place '
        'heard before', () async {
      final (engine, plugin, _) = await _playing();
      plugin.tick(_minute);

      plugin
        ..position = Duration.zero
        ..playOnAt(index);
      await pumpEventQueue();
      plugin.failAt(Duration.zero);

      expect(engine.position, Duration.zero);
    });
  }
}
