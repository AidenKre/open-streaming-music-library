// What the next press does after the sound ended by itself.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/playback_engine.dart';

import '../helpers/running_queue.dart';

const _at = Duration(seconds: 40);

void main() {
  _brokenStreamTests();
  _offlineEndTests();
}

/// `a b c` at [_at] into `a`, whose stream has just failed and left the audio
/// player unable to start anything.
Future<RunningQueue> _brokenOnA() async {
  final queue = await RunningQueue.create(['a', 'b', 'c']);
  // The server names the file it already served: a failure of unknown cause,
  // which skips nothing.
  await queue.setFileVersions(1);
  queue.server.fileVersions['a'] = 1;
  await queue.start(['a', 'b', 'c'], at: 'a');
  await queue.playTo(_at);
  final failed = queue.nextTask('source failure');
  queue.engine
    ..emitSourceFailure()
    ..needsSeed = true;
  await (await failed).settled;
  return queue;
}

void _brokenStreamTests() {
  final presses =
      <String, (String, Duration, Future<void> Function(RunningQueue))>{
        'Next': ('b', Duration.zero, (queue) => queue.player.skipNext()),
        'a tap': (
          'c',
          Duration.zero,
          (queue) async =>
              queue.player.skipToTrack((await queue.itemIds()).last),
        ),
        'Play': ('a', _at, (queue) => queue.player.resume()),
        'a seek': (
          'a',
          const Duration(seconds: 50),
          (queue) => queue.player.seek(const Duration(seconds: 50)),
        ),
      };
  for (final MapEntry(key: name, value: (track, from, press))
      in presses.entries) {
    test('after a stream failed, $name loads anew and plays', () async {
      final queue = await _brokenOnA();
      final seeds = queue.engine.seedCalls.length;
      final seeks = queue.engine.seekedItems.length;

      await press(queue);
      await queue.settled();

      expect(queue.engine.seedCalls, hasLength(seeds + 1));
      final seed = queue.engine.seedCalls.last;
      final entry = seed.entries.singleWhere(
        (e) => e.itemId == seed.currentItemId,
      );
      expect((entry.uuidId, seed.initialPosition), (track, from));
      expect(queue.engine.wantsPlaying, isTrue);
      expect(queue.engine.seekedItems, hasLength(seeks));
    });
  }
}

/// `a b` with only `a` downloaded, playing `a` offline.
Future<RunningQueue> _offlineOnA() async {
  final queue = await RunningQueue.create(['a', 'b'], downloaded: ['a']);
  await queue.start(['a', 'b'], at: 'a');
  await queue.playTo(_at);
  queue.goOffline();
  return queue;
}

/// The engine could not go on to the [index]th entry of the queue.
Future<void> _cannotPlay(RunningQueue queue, int index) async {
  final ids = await queue.itemIds();
  final reported = queue.nextTask('unavailable advance');
  queue.engine.emitUnavailableAdvance(
    UnavailableAdvance(itemId: ids[index], playPosition: index),
  );
  await (await reported).settled;
}

void _offlineEndTests() {
  for (final (name, index, position) in [
    // The song ran to its end: it starts again.
    ('the song after it cannot play', 1, Duration.zero),
    // Its own file went away: it goes on where it was.
    ('its own download is gone', 0, _at),
  ]) {
    test('at the end of the downloaded songs, when $name, Play starts the song '
        'that is shown', () async {
      final queue = await _offlineOnA();

      await _cannotPlay(queue, index);
      expect(queue.shown, ('a', position, false));
      expect(await queue.storedPlace(), ('a', position.inMilliseconds));
      final seeds = queue.engine.seedCalls.length;

      await queue.player.resume();
      await queue.settled();

      expect(queue.engine.seedCalls, hasLength(seeds + 1));
      final seed = queue.engine.seedCalls.last;
      expect(seed.currentItemId, (await queue.itemIds()).first);
      expect(seed.initialPosition, position);
      expect(queue.engine.wantsPlaying, isTrue);
      expect(queue.shown, ('a', position, true));
    });
  }
}
