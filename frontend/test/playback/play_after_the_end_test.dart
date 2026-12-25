// Play once the queue has played to its end.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/playback_engine.dart';
import 'package:frontend/playback/playback_wiring.dart';

import '../helpers/running_queue.dart';

const _nearTheEnd = Duration(minutes: 3);
const _thirtySeconds = Duration(seconds: 30);

void main() {
  _pressTests();
  _afterThePressTests();
}

/// The queue [uuids], which has played its last track to the end.
Future<RunningQueue> _ended(List<String> uuids) async {
  final queue = await RunningQueue.create([...uuids, 'x']);
  await queue.start(uuids, at: uuids.last);
  await queue.playTo(_nearTheEnd);
  await queue.playToTheEnd();
  return queue;
}

void _pressTests() {
  final presses = <String, Future<void> Function(RunningQueue queue)>{
    'the app': (queue) => queue.player.togglePlayPause(),
    'the media controls': (queue) {
      queue.container.listen(playbackWiringProvider, (_, _) {});
      return queue.mediaSession.play();
    },
  };
  for (final MapEntry(key: place, value: press) in presses.entries) {
    test('Play from $place starts the only track from its beginning', () async {
      final queue = await _ended(['a']);
      final loads = queue.engine.seedCalls.length;

      await press(queue);
      await queue.settled();
      expect(queue.engine.playedFrom.last, Duration.zero);
      expect(queue.engine.wantsPlaying, isTrue);
      expect(queue.shown, ('a', Duration.zero, true));
      expect(queue.engine.seedCalls, hasLength(loads));
    });
  }

  test('Play starts the last of several tracks again, not the first', () async {
    final queue = await _ended(['b', 'a']);
    await queue.player.resume();
    expect(queue.shown, ('a', Duration.zero, true));
    expect(queue.engine.playedFrom.last, Duration.zero);
  });

  test('Play after the end and a Stop starts from the beginning', () async {
    final queue = await _ended(['a']);
    await queue.player.stop();
    await queue.player.resume();
    expect(queue.engine.seedCalls.last.initialPosition, Duration.zero);
    expect(queue.shown, ('a', Duration.zero, true));
  });
}

void _afterThePressTests() {
  test('a place chosen after the end is where Play goes on, and the next end '
      'starts over again', () async {
    final queue = await _ended(['a']);
    await queue.player.seek(_thirtySeconds);
    await queue.player.resume();
    expect(queue.engine.playedFrom.last, _thirtySeconds);

    await queue.playTo(_nearTheEnd);
    await queue.playToTheEnd();
    await queue.player.resume();
    expect(queue.engine.playedFrom.last, Duration.zero);
  });

  test('a track added as the ended one starts again plays after it', () async {
    final queue = await _ended(['a']);
    await queue.player.resume();
    await queue.addToQueue(['x']);
    expect(queue.shown, ('a', Duration.zero, true));
    expect(queue.engine.currentUuid, 'a');
    expect(await queue.uuids(), ['a', 'x']);

    queue.engine.emitPlayerState(
      const EngineTransportState(true, EngineProcessingState.ready),
    );
    await queue.playToTheEnd();
    await queue.settled();
    expect(queue.engine.currentUuid, 'x');
  });
}
