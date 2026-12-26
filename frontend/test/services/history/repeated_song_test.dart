// What the engine tells of one song on repeat, as the history counts it and
// as the sound levels follow it.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/repositories/queue_repository.dart';
import 'package:frontend/services/history/listen_tracker.dart';

import '../../helpers/playlist_audio_plugin.dart';

QueuePlaybackEntry _entry(int itemId) => QueuePlaybackEntry(
  itemId: itemId,
  queueType: QueueItemTypes.main,
  canonicalPosition: itemId,
  playPosition: itemId,
  uuidId: 'u$itemId',
);

void main() {
  group('one song on repeat', _roundTests);
}

void _roundTests() {
  test('three rounds of one song are three listens, and the song that follows '
      'is followed from its start', () async {
    final plugin = PlaylistAudioPlugin()..playing = true;
    final engine = JustAudioEngine(plugin, streamBaseUrl: 'http://server:9');
    addTearDown(engine.dispose);
    final tracker = ListenTracker();
    final closed = <ListenOccurrence>[];
    var seconds = 0;
    final listening = engine.observations.listen((observation) {
      final update = tracker.observe(
        observation,
        monotonicMicros: seconds * Duration.microsecondsPerSecond,
        nowUtcMs: seconds * 1000,
      );
      if (update.closed case final listen?) closed.add(listen);
    });
    addTearDown(listening.cancel);
    await engine.setSeed([_entry(1)], currentItemId: 1, autoPlay: true);
    await engine.setLoopMode(EngineLoopMode.all);
    await engine.whenApplied();
    await pumpEventQueue();

    for (var round = 0; round < 3; round++) {
      for (var at = 1; at <= 3; at++) {
        seconds++;
        plugin.tick(Duration(seconds: at));
        await pumpEventQueue();
      }
      plugin.playOnAt(0);
      await pumpEventQueue();
    }
    expect([
      for (final listen in closed) (listen.itemId, listen.creditedMicros),
    ], List.filled(3, (1, 3 * Duration.microsecondsPerSecond)));

    await engine.addEntries([_entry(2)]);
    await engine.whenApplied();
    plugin.tick(const Duration(seconds: 45));
    plugin.moveTo(1);
    final early = engine.playingSound!;
    plugin.tick(const Duration(milliseconds: 200));
    expect(engine.playingSound!.itemId, 2);
    expect(engine.playingSound!.id, isNot(early.id));
  });
}
