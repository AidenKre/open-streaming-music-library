import 'package:flutter_test/flutter_test.dart';

import '../helpers/running_queue.dart';

void main() {
  _movedOnTests();
  _savedPlaceTests();
}

const _tenSeconds = Duration(seconds: 10);
const _fortySeconds = Duration(seconds: 40);

/// The queue a b that plays `a`, with the ids of both entries.
Future<(RunningQueue, int, int)> _playingA() async {
  final queue = await RunningQueue.create(['a', 'b']);
  await queue.start(['a', 'b'], at: 'a');
  final [a, b] = await queue.itemIds();
  return (queue, a, b);
}

Future<int?> _storedPosition(RunningQueue queue) async =>
    (await queue.repo.getActiveSession())?.currentPositionMs;

void _movedOnTests() {
  test('a seek that waits while the player skips to the next entry is '
      'dropped, and one made for that entry is not', () async {
    final (queue, a, b) = await _playingA();

    final skip = queue.player.skipNext();
    final seek = queue.player.seek(_fortySeconds, onItemId: a);
    await Future.wait([skip, seek]);
    await queue.settled();

    expect(queue.state.queue.currentItemId, b);
    expect(queue.engine.position, Duration.zero);
    expect(queue.state.playback.position, Duration.zero);
    expect(await _storedPosition(queue), 0);

    await queue.player.seek(_tenSeconds, onItemId: b);
    expect(queue.engine.position, _tenSeconds);
    expect(await _storedPosition(queue), 10000);
  });

  test('a seek is dropped when only the engine has moved on yet; one that '
      'names no entry goes to what plays', () async {
    final (queue, a, b) = await _playingA();
    queue.engine.commitSilently(b);
    expect(queue.state.queue.currentItemId, a);

    await queue.player.seek(_fortySeconds, onItemId: a);
    expect(queue.engine.position, Duration.zero);
    expect(queue.state.playback.position, Duration.zero);

    await queue.player.seek(_tenSeconds);
    expect(queue.engine.position, _tenSeconds);
  });
}

void _savedPlaceTests() {
  test('Previous on a paused track saves its start, though the audio player '
      'reports nothing once it is there', () async {
    final (queue, a, _) = await _playingA();
    await queue.player.seek(_fortySeconds);
    await queue.player.pause();
    await queue.settled();
    expect(await _storedPosition(queue), 40000);

    await queue.player.skipPrevious();
    await queue.settled();
    expect(queue.state.queue.currentItemId, a);
    expect(await _storedPosition(queue), 0);
  });
}
