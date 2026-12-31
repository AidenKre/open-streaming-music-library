// Next, Previous and a tap in the queue while the audio player is still busy,
// against the real engine, which does one thing at a time.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/just_audio_engine.dart';
import 'package:frontend/services/settings_service.dart';

import '../helpers/playlist_audio_plugin.dart';
import '../helpers/running_queue.dart';

typedef _Press = Future<void> Function(RunningQueue queue);

void main() {
  group('Next', _nextTwiceTest);
  group('another press', _otherPressTests);
  group('a later move', _laterMoveTests);
  group('a change of quality', _qualityTests);
}

/// The queue a, b, c at a, streamed. From then on the seeks and loads of the
/// audio player do not end.
Future<(RunningQueue, PlaylistAudioPlugin)> _playingA({
  int repeatPresses = 0,
}) async {
  final plugin = PlaylistAudioPlugin();
  final engine = JustAudioEngine(plugin, streamBaseUrl: 'http://server:9');
  addTearDown(engine.dispose);
  final queue = await RunningQueue.create(['a', 'b', 'c'], playedBy: engine);
  await queue.start(['a', 'b', 'c'], at: 'a');
  for (var i = 0; i < repeatPresses; i++) {
    await queue.player.cycleQueueRepeatMode();
  }
  plugin.holdsMoves = true;
  await queue.player.seek(const Duration(seconds: 100));
  return (queue, plugin);
}

Future<void> _press(RunningQueue queue, _Press press) async {
  await press(queue);
  await pumpEventQueue();
}

void _nextTwiceTest() {
  test('Next during a seek that does not end loads the next track, and so '
      'does Next during that load', () async {
    final (queue, plugin) = await _playingA();
    await _press(queue, (queue) => queue.player.skipNext());
    expect(plugin.loads, ['a', 'b']);
    await _press(queue, (queue) => queue.player.skipNext());
    expect(plugin.loads, ['a', 'b', 'c']);

    // The seek and both loads end, the older two too late to count.
    await plugin.endMove();
    await plugin.endMove();
    await plugin.endMove();
    plugin.tick(const Duration(seconds: 3));
    await pumpEventQueue();
    expect(queue.shown, ('c', const Duration(seconds: 3), true));
  });
}

void _otherPressTests() {
  Future<void> previous(RunningQueue queue) => queue.player.skipPrevious();
  Future<void> next(RunningQueue queue) => queue.player.skipNext();
  Future<void> tapThird(RunningQueue queue) async =>
      queue.player.skipToTrack((await queue.itemIds())[2]);
  final presses = <String, (int, _Press, String)>{
    'Previous, which starts the track again,': (0, previous, 'a'),
    'a tap on the third track': (0, tapThird, 'c'),
    'Next under repeat one': (2, next, 'a'),
  };
  for (final MapEntry(key: name, value: (repeats, press, loaded))
      in presses.entries) {
    test('$name does not wait for a seek', () async {
      final (queue, plugin) = await _playingA(repeatPresses: repeats);
      await _press(queue, press);
      expect(plugin.loads, ['a', loaded]);
    });
  }
}

void _laterMoveTests() {
  test('Next after the first of two seeks has ended does not wait for the '
      'second', () async {
    final (queue, plugin) = await _playingA();
    await queue.player.seek(const Duration(seconds: 110));
    await plugin.endMove();
    await _press(queue, (queue) => queue.player.skipNext());
    expect(plugin.loads, ['a', 'b']);
  });

  test('Next during a change of quality that does not end loads the next '
      'track', () async {
    final (queue, plugin) = await _playingA();
    // The seek ends, so that only the rebuild is on its way.
    await plugin.endMove();
    queue.container
        .read(settingsProvider.notifier)
        .setStreamQualityTemporary('320');
    await pumpEventQueue();
    await _press(queue, (queue) => queue.player.skipNext());
    expect(plugin.loads, ['a', 'b']);
  });
}

/// Changes the quality while seeks and loads are held, then ends [moves] of
/// them, the rebuild's own seek last.
Future<void> _changeQualityAndEnd(
  RunningQueue queue,
  PlaylistAudioPlugin plugin, {
  required int moves,
}) async {
  queue.container
      .read(settingsProvider.notifier)
      .setStreamQualityTemporary('320');
  await pumpEventQueue();
  for (var i = 0; i < moves; i++) {
    await plugin.endMove();
  }
}

void _qualityTests() {
  test('a change of quality while a seek waits goes on at the place of that '
      'seek', () async {
    final (queue, plugin) = await _playingA();
    await queue.player.seek(const Duration(seconds: 110));
    await _changeQualityAndEnd(queue, plugin, moves: 3);
    expect(plugin.places.last, 110);
  });

  test('a change of quality during a seek in the first load of a song goes on '
      'at the place of that seek', () async {
    final plugin = PlaylistAudioPlugin()..holdsMoves = true;
    final engine = JustAudioEngine(plugin, streamBaseUrl: 'http://server:9');
    addTearDown(engine.dispose);
    final queue = await RunningQueue.create(['a'], playedBy: engine);
    await queue.start(['a'], at: 'a');
    await queue.player.seek(const Duration(seconds: 100));
    await _changeQualityAndEnd(queue, plugin, moves: 3);
    expect(plugin.places.last, 100);
  });
}
