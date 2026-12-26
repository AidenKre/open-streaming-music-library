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
  _restartTests();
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

void _restartTests() {
  test('after a new start of the app the last track of an ended queue plays '
      'from its beginning', () async {
    final ended = await _ended(['b', 'a']);
    // The player tells the place of the end once more, later.
    ended.clock.advance(const Duration(seconds: 6));
    ended.engine.emitPosition(_nearTheEnd + const Duration(seconds: 1));
    await pumpEventQueue();
    await ended.settled();
    await ended.player.pause();
    final (at, milliseconds) = await ended.storedPlace();

    final queue = await RunningQueue.create(
      ['b', 'a'],
      saved: SavedPlace(
        ['b', 'a'],
        at: at!,
        position: Duration(milliseconds: milliseconds!),
      ),
    );
    await queue.player.togglePlayPause();
    expect(queue.shown, ('a', Duration.zero, true));
    expect(queue.engine.playedFrom.last, Duration.zero);
  });

  test('the end is saved as the beginning, and a place chosen after it as '
      'itself', () async {
    final queue = await _ended(['a']);
    await queue.settled();
    expect(await queue.storedPlace(), ('a', 0));
    await queue.player.seek(_thirtySeconds);
    expect(await queue.storedPlace(), ('a', 30000));
  });
}
