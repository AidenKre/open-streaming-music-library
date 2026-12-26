// Pause, and headphones pulled out, while a new list is being prepared.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/playback/playback_requests.dart';

import '../helpers/running_queue.dart';

const _list = PlayList(['a', 'b', 'c', 'd', 'e'], 1, ListSource('search'));

/// The list, at its second track and not started.
const _listPaused = ('b', Duration.zero, false);

void main() {
  group('a pause while a list is prepared', _pauseTests);
  group('headphones pulled out', _headphoneTests);
  group('a move after a pause', _moveTests);
}

Future<RunningQueue> _library() =>
    RunningQueue.create(['a', 'b', 'c', 'd', 'e', 'x']);

Future<RunningQueue> _playingX() async {
  final queue = await _library();
  await queue.start(['x'], at: 'x');
  return queue;
}

/// Submits [_list], runs [press] while its tracks are read and waits for it.
Future<void> _pressWhileRead(
  RunningQueue queue,
  Future<void> Function() press,
) async {
  final tracks = Completer<ReplaceQueue>();
  final started = queue.submit(PlayOnceRead(() => tracks.future));
  await press();
  tracks.complete(_list);
  await started;
}

void _expectSilent(RunningQueue queue) {
  expect(queue.shown, _listPaused);
  expect(queue.engine.wantsPlaying, isFalse);
  expect(queue.engine.seedCalls.last.autoPlay, isFalse);
}

void _pauseTests() {
  test('a Pause while the tracks are read leaves the list paused, and a Play '
      'pressed after a Pause still plays', () async {
    final queue = await _playingX();
    await _pressWhileRead(queue, () => queue.player.pause());
    _expectSilent(queue);

    await _pressWhileRead(queue, () async {
      await queue.player.pause();
      await queue.player.resume();
    });
    expect(queue.shown, ('b', Duration.zero, true));

    // The Pause still waits its turn when the list is asked for.
    unawaited(queue.player.pause());
    await queue.submit(_list);
    expect(queue.shown, ('b', Duration.zero, true));
  });

  test('a Pause once the list is written leaves it paused', () async {
    final queue = await _playingX();
    queue.pressAsNextQueueIsWritten(() => unawaited(queue.player.pause()));
    await queue.submit(_list);
    _expectSilent(queue);
  });
}

void _headphoneTests() {
  for (final (name, create) in [
    ('while music plays', _playingX),
    ('before anything has played', _library),
  ]) {
    test('$name leave the list paused', () async {
      final queue = await create();
      await _pressWhileRead(queue, () async => queue.player.onBecameNoisy());
      _expectSilent(queue);
    });
  }
}

void _moveTests() {
  Future<void> next(RunningQueue queue) => queue.player.skipNext();
  Future<void> previous(RunningQueue queue) => queue.player.skipPrevious();
  Future<void> tapThird(RunningQueue queue) async =>
      queue.player.skipToTrack((await queue.itemIds())[2]);
  Future<void> nextUnderRepeatOne(RunningQueue queue) async {
    await queue.player.cycleQueueRepeatMode();
    await queue.player.cycleQueueRepeatMode();
    await queue.player.skipNext();
  }

  final moves = <String, Future<void> Function(RunningQueue)>{
    'Next': next,
    'Previous': previous,
    'a tap in the queue': tapThird,
    'Next under repeat one': nextUnderRepeatOne,
  };
  for (final MapEntry(key: name, value: move) in moves.entries) {
    test('$name asks for play again, and a Pause after it wins', () async {
      final queue = await _library();
      await queue.start(['d', 'x', 'e'], at: 'x');

      await _pressWhileRead(queue, () async {
        await queue.player.pause();
        await move(queue);
      });
      expect(queue.shown, ('b', Duration.zero, true));
      expect(queue.engine.wantsPlaying, isTrue);
      expect(queue.engine.seedCalls.last.autoPlay, isTrue);

      await _pressWhileRead(queue, () async {
        await move(queue);
        await queue.player.pause();
      });
      _expectSilent(queue);
    });
  }
}
