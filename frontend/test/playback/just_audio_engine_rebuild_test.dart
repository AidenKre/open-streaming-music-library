import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';

import '../helpers/playlist_audio_plugin.dart';
import '../helpers/queue_fixtures.dart';
import '../helpers/server_binding.dart' show SettablePermit;

void main() {
  group('the position of a rebuild', _waitingSeekTests);
  group('a track the plugin has played on into', _playedOnTests);
  test('the position is the one before the reset of a failed load', () async {
    final permit = SettablePermit(allow: false);
    final plugin = _StopLosesPosition();
    final engine = await _seeded(plugin, permit: permit);
    plugin
      ..tick(const Duration(seconds: 42))
      ..fail('unauthorized');
    await pumpEventQueue();

    permit.allow = true;
    await engine.refreshWithheldMediaTokens();
    await pumpEventQueue();

    expect(plugin.places, [42]);
  });
}

class _StopLosesPosition extends PlaylistAudioPlugin {
  @override
  Future<void> stop() async => position = Duration.zero;
}

/// An engine that loads the tracks 1, 2 and 3 and stands on the first.
Future<JustAudioEngine> _seeded(
  PlaylistAudioPlugin plugin, {
  SettablePermit? permit,
}) async {
  final engine = JustAudioEngine(
    plugin,
    streamBaseUrl: 'http://server:9',
    streamMediaToken: permit == null ? null : 'token',
    mediaTokenPermit: permit,
  );
  addTearDown(engine.dispose);
  await engine.setSeed([
    playbackEntry(1),
    playbackEntry(2),
    playbackEntry(3),
  ], currentItemId: 1);
  await pumpEventQueue();
  return engine;
}

void _waitingSeekTests() {
  final rebuilds = <String, Future<void> Function(JustAudioEngine)>{
    'the streams': (engine) => engine.rebuildStreams(),
    'the sources without a token': (engine) =>
        engine.refreshWithheldMediaTokens(),
  };
  for (final MapEntry(key: what, value: rebuild) in rebuilds.entries) {
    test('a seek that waits for the load is kept when $what are built '
        'again', () async {
      final permit = SettablePermit(allow: false);
      final plugin = PlaylistAudioPlugin()..holdsMoves = true;
      final engine = await _seeded(plugin, permit: permit);
      await engine.seek(const Duration(minutes: 2));
      permit.allow = true;
      await rebuild(engine);
      await pumpEventQueue();

      await plugin.endMove(); // the load
      await plugin.endMove(); // the seek that waited
      await plugin.endMove(); // back to the place after the rebuild

      expect(plugin.places, [120, 120]);
    });
  }
}

/// Holds a seek, so that [rebuild] waits behind it, and has the plugin play
/// on into the second track meanwhile.
Future<(JustAudioEngine, PlaylistAudioPlugin)> _playedOn(
  Future<void> Function(JustAudioEngine) rebuild, {
  SettablePermit? permit,
}) async {
  final plugin = PlaylistAudioPlugin();
  final engine = await _seeded(plugin, permit: permit);
  plugin.holdsMoves = true;
  await engine.seek(const Duration(seconds: 10));
  await pumpEventQueue();
  await rebuild(engine);
  plugin
    ..moveTo(1)
    ..tick(const Duration(seconds: 3));
  // The held seek ends where it was made, in the track that is left.
  await plugin.endMove();
  return (engine, plugin);
}

void _playedOnTests() {
  test('it is gone back to after the streams are built again', () async {
    final (engine, plugin) = await _playedOn(
      (engine) => engine.rebuildStreams(),
    );
    await plugin.endMove();

    expect(plugin.places, [10, 10]);
    expect(engine.currentItemId, 2);
  });

  test('it is gone back to at its own place when the streams lose their '
      'token', () async {
    final (engine, plugin) = await _playedOn(
      (engine) => engine.releaseRemoteSources(includeCurrent: true),
      permit: SettablePermit(allow: true),
    );
    await plugin.endMove();

    expect(plugin.places, [10, 10]);
    expect(engine.currentItemId, 2);
  });

  test('it is not left when a download takes the place of the track before '
      'it', () async {
    final (engine, plugin) = await _playedOn(
      (engine) => engine.refreshLoadedSourcesForAvailabilityChanges([
        playbackEntry(1, filePath: '/dl/u1.m4a'),
        playbackEntry(2),
      ]),
    );

    expect(plugin.places, [10]);
    expect(engine.currentItemId, 2);
  });
}
