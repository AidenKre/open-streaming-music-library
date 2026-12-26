import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';

import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/repositories/queue_repository.dart';

import '../helpers/playlist_audio_plugin.dart';

void main() {
  _waitingSeekTests();
  group('a seek for a track that is left', _leftTrackTests);
}

void _waitingSeekTests() {
  test('of the seeks that wait for a slow one only the last is made, and one '
      'after it is made too', () async {
    final plugin = PlaylistAudioPlugin()..holdsMoves = true;
    final engine = JustAudioEngine(plugin);
    addTearDown(engine.dispose);
    for (final seconds in [10, 15, 20, 25]) {
      await engine.seek(Duration(seconds: seconds));
      await pumpEventQueue();
    }
    expect(plugin.places, [10]);

    await plugin.endMove();
    expect(plugin.places, [10, 25]);
    await plugin.endMove();
    expect(plugin.places, [10, 25]);

    await engine.seek(const Duration(seconds: 5));
    await pumpEventQueue();
    expect(plugin.places, [10, 25, 5]);
  });
}

QueuePlaybackEntry _entry(int itemId) => QueuePlaybackEntry(
  itemId: itemId,
  queueType: QueueItemTypes.main,
  canonicalPosition: itemId,
  playPosition: itemId,
  uuidId: 'u$itemId',
);

/// An engine that has loaded [items] and stands on [at]. From then on its
/// seeks and loads are held.
Future<(JustAudioEngine, PlaylistAudioPlugin)> _loaded(
  List<int> items, {
  required int at,
}) async {
  final plugin = PlaylistAudioPlugin();
  final engine = JustAudioEngine(plugin, streamBaseUrl: 'http://server:9');
  addTearDown(engine.dispose);
  await engine.setSeed([for (final id in items) _entry(id)], currentItemId: at);
  await engine.whenApplied();
  plugin.holdsMoves = true;
  return (engine, plugin);
}

Future<void> _seek(JustAudioEngine engine, int seconds) async {
  await engine.seek(Duration(seconds: seconds));
  await pumpEventQueue();
}

void _leftTrackTests() {
  test('a seek that waits while the engine plays on to the next track is '
      'dropped', () async {
    final (engine, plugin) = await _loaded([1, 2], at: 1);
    final observed = <PlaybackObservation>[];
    final listening = engine.observations.listen(observed.add);
    addTearDown(listening.cancel);
    await _seek(engine, 10);
    plugin.moveTo(1);
    await _seek(engine, 175);
    await plugin.endMove();

    expect(plugin.places, [10]);
    expect(engine.currentItemId, 2);
    expect(
      observed.map((o) => o.transitionCause),
      contains(PlaybackTransitionCause.naturalAdvance),
    );
  });

  test('a move to an item drops the seek that waits, and a track loaded before '
      'the current one does not', () async {
    final (engine, plugin) = await _loaded([1, 2], at: 1);
    await _seek(engine, 10);
    await _seek(engine, 20);
    await engine.seekToItem(2);
    await plugin.endMove();
    await plugin.endMove();
    expect(plugin.places, [10, 0]);

    final (other, behind) = await _loaded([2, 3], at: 2);
    await _seek(other, 10);
    await other.addEntries([_entry(1)]);
    await _seek(other, 20);
    await behind.endMove();
    await behind.endMove();
    expect(behind.places, [10, 20]);
  });
}
