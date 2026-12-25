// Presses of Next, Previous and a row that come faster than they are carried
// out, or while a sync runs.
import 'package:flutter_test/flutter_test.dart';

import '../helpers/running_queue.dart';

void main() {
  _duringSyncTests();
  _countTests();
  _lateReportTests();
}

List<String> _tracks(int count) => [for (var i = 0; i < count; i++) 't$i'];

Future<RunningQueue> _playing(int count, {required String at}) async {
  final queue = await RunningQueue.create(_tracks(count));
  await queue.start(_tracks(count), at: at);
  return queue;
}

/// Expects that [uuid] sounds, is shown and is saved.
Future<void> _expectPlays(RunningQueue queue, String uuid) async {
  await queue.settled();
  expect(queue.engine.currentUuid, uuid);
  expect(queue.shown, (uuid, Duration.zero, true));
  expect(await queue.storedPlace(), (uuid, 0));
}

void _duringSyncTests() {
  test('Next goes to the track behind the playing one after a sync has removed '
      'earlier ones, before the player hears of it', () async {
    final queue = await _playing(14, at: 't10');
    await queue.syncDeletes(['t2', 't3']);
    await queue.player.skipNext();
    await _expectPlays(queue, 't11');
  });

  test('Previous goes to the track before the playing one after a sync has '
      'removed earlier ones', () async {
    final queue = await _playing(14, at: 't10');
    await queue.syncDeletes(['t2', 't3']);
    await queue.player.skipPrevious();
    await _expectPlays(queue, 't9');
  });

  test('with repeat of all, Next at the last track goes to the first one that '
      'is left, and Previous goes back', () async {
    final queue = await _playing(6, at: 't4');
    await queue.player.cycleQueueRepeatMode();
    await queue.syncDeletes(['t0', 't2']);
    await queue.player.skipNext();
    await _expectPlays(queue, 't5');
    await queue.player.skipNext();
    await _expectPlays(queue, 't1');
    await queue.player.skipPrevious();
    await _expectPlays(queue, 't5');
  });
}

void _countTests() {
  test('three presses of Next at once move three tracks', () async {
    final queue = await _playing(6, at: 't0');
    await Future.wait([for (var i = 0; i < 3; i++) queue.player.skipNext()]);
    await _expectPlays(queue, 't3');
  });

  test('Next and Previous at once end where they began; of two presses of '
      'Previous 4 seconds into a track the first goes to its start', () async {
    final queue = await _playing(6, at: 't2');
    await Future.wait([queue.player.skipNext(), queue.player.skipPrevious()]);
    await _expectPlays(queue, 't2');

    await queue.playTo(const Duration(seconds: 4));
    final moves = queue.engine.seekedItems.length;
    await Future.wait([
      queue.player.skipPrevious(),
      queue.player.skipPrevious(),
    ]);
    await _expectPlays(queue, 't1');
    expect(queue.engine.seekedItems, hasLength(moves + 1));
  });
}

void _lateReportTests() {
  test('a track tapped right after Next stays the shown one, and the next Next '
      'counts from it', () async {
    final queue = await _playing(80, at: 't0');
    final tapped = (await queue.itemIds())[75];
    await Future.wait([
      queue.player.skipNext(),
      queue.player.skipToTrack(tapped),
    ]);
    await pumpEventQueue();
    await _expectPlays(queue, 't75');

    await queue.player.skipNext();
    await _expectPlays(queue, 't76');
  });
}
