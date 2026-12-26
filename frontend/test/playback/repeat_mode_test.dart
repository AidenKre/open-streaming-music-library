import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/queue_repeat_mode.dart';

import '../helpers/running_queue.dart';

void main() {
  _lastTrackTests();
  _restoredTests();
}

const _place = Duration(seconds: 40);

/// The queue `a b c` of the last run, standing on `c`, with [repeat].
Future<RunningQueue> _restoredAtTheLast(QueueRepeatMode repeat) =>
    RunningQueue.create(
      ['c', 'b', 'a'],
      saved: SavedPlace(
        const ['a', 'b', 'c'],
        at: 'c',
        position: _place,
        repeat: repeat,
      ),
    );

void _lastTrackTests() {
  // Offline the next track is looked up in another way.
  for (final offline in [false, true]) {
    test('${offline ? 'offline' : 'online'}, Next at the last track goes to '
        'the first with repeat all and stays without repeat', () async {
      for (final (repeat, expected) in [
        (QueueRepeatMode.all, 'a'),
        (QueueRepeatMode.off, 'c'),
      ]) {
        final queue = await _restoredAtTheLast(repeat);
        for (final uuid in ['a', 'b', 'c']) {
          await queue.download(uuid);
        }
        if (offline) queue.goOffline();
        await queue.player.skipNext();
        await queue.settled();
        expect(queue.shown.$1, expected, reason: repeat.name);
      }
    });
  }
}

void _restoredTests() {
  for (final repeat in QueueRepeatMode.values) {
    test('a queue saved with repeat ${repeat.name} comes back with '
        'it', () async {
      final queue = await _restoredAtTheLast(repeat);
      expect(queue.shown, ('c', _place, false));
      expect(queue.state.queue.repeatMode, repeat);
      expect((await queue.repo.getActiveSession())?.repeatMode, repeat.name);
    });
  }
}
