import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../helpers/running_queue.dart';

void main() {
  test('a queue that was replaced is deleted; one that could not be replaced '
      'plays on', () async {
    final queue = await RunningQueue.create(['a', 'b', 'c', 'd']);
    await queue.start(['a', 'b'], at: 'a');
    await queue.start(['c', 'd'], at: 'd');
    expect(await queue.storedQueues(), ['cd']);
    await queue.playTo(const Duration(seconds: 9));

    queue.engine.seedFailuresAfterReplacing = 1;
    final outcome = await queue.request(
      const PlayList(['a'], 0, ListSource('search')),
    );
    expect(outcome, isA<Failed>());
    expect(await queue.storedQueues(), ['cd']);
    expect(await queue.storedPlace(), ('d', 0));
    expect(queue.shown, ('d', const Duration(seconds: 9), true));
  });

  test('a start does not wait until the replaced queue is deleted', () async {
    final queue = await RunningQueue.create(['a', 'b']);
    await queue.start(['a'], at: 'a');
    final deletion = queue.holdDeletions();
    final started = queue.start(['b'], at: 'b');
    await Future.any([deletion.asked, started]);
    expect(deletion.wasAsked, isTrue);
    expect(queue.shown, ('b', Duration.zero, true));
    await queue.player.pause();
    expect(queue.shown, ('b', Duration.zero, false));
    expect(await queue.storedQueues(), ['a', 'b']);

    deletion.release();
    await started;
    expect(await queue.storedQueues(), ['b']);
  });
}
