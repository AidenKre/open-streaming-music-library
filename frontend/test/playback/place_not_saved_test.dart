// A step in the queue while its place cannot be written.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/playback_issue_bus.dart';

import '../helpers/running_queue.dart';

void main() {
  _skipTest();
  _farTapTest();
  _interruptionTest();
}

/// A queue of [uuids] at its first, on a disk that has filled up since.
Future<RunningQueue> _full(List<String> uuids) async {
  final queue = await RunningQueue.create(uuids);
  await queue.start(uuids, at: uuids.first);
  queue.failPlaceWrites();
  return queue;
}

void _skipTest() {
  test('Next works, and the failed save is published', () async {
    final queue = await _full(['a', 'b', 'c']);
    final issues = queue.collectIssues();

    await expectLater(queue.player.skipNext(), completes);
    await queue.settled();

    expect(queue.shown, ('b', Duration.zero, true));
    expect(queue.engine.wantsPlaying, isTrue);
    expect(
      issues.whereType<PlaybackTaskFailed>().map((f) => f.task),
      everyElement('cursor save'),
    );
    expect(issues.whereType<PlaybackTaskFailed>(), isNotEmpty);
  });
}

void _farTapTest() {
  test('a tap on a track that has to be loaded first plays it', () async {
    final queue = await _full(sixtyTracks);
    await queue.player.pause();

    await expectLater(
      queue.player.skipToTrack((await queue.itemIds()).last),
      completes,
    );

    expect(queue.engine.wantsPlaying, isTrue);
  });
}

void _interruptionTest() {
  test('the music goes on after a phone call', () async {
    final queue = await _full(['a', 'b']);

    queue.player.onInterruptionBegan();
    queue.player.onInterruptionEnded(shouldResume: true);
    // Behind both in the lane.
    await queue.player.setVolume(1);
    await queue.settled();

    expect(queue.engine.wantsPlaying, isTrue);
  });
}
